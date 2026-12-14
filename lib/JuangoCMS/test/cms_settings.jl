# Settings (src/settings/models.jl, templates.jl), with Wagtail's own tests ported: wagtail/contrib/settings/tests/
# site_specific/test_model.py, test_templates.py and test_forms.py, and generic/test_model.py and test_templates.py.
# Wagtail's test classes are the testsets, their test methods comments. Left out, each noted where it would be: the
# Jinja2 tests (TestSiteSettingsJinja, GenericSettingJinjaContextProcessorTestCase: Juango has one template engine).
# Pickling is Juango's cache serialization (cache_encode / cache_decode: what a cache stores of a model).
# julia --project=test lib/JuangoCMS/test/cms_settings.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(ST_SETUP_DONE) || include(joinpath(@__DIR__, "cms_settings_setup.jl"))

# --- site_specific/test_model.py: SettingModelTestCase ---------------------------------------------------------------

"Wagtail's `_create_importantpagessitesetting_object`."
st_important_pages_site(m) = create(STG.ImportantPagesSiteSetting; site = m.default_site, sign_up_page = m.default_site.root_page,
                                    general_terms_page = m.default_site.root_page, privacy_policy_page = m.other_site.root_page)
"Wagtail's `cache_encode` round trip (pickle.loads(pickle.dumps(obj)))."
st_pickle(o) = Juango.cache_decode(Juango.cache_encode(o))

@testset "SettingModelTestCase" begin
    st_block() do
        m = st_mixin(; site = true)
        # test_for_site_returns_expected_settings
        @test for_site(STG.TestSiteSetting, m.default_site) == m.default_settings
        @test for_site(STG.TestSiteSetting, m.other_site) == m.other_settings
        # test_for_site_raises_does_not_exist_when_site_is_none
        @test_throws Juango.DoesNotExist for_site(STG.TestSiteSetting, nothing)
        # test_for_request_returns_expected_settings
        @test for_request(STG.TestSiteSetting, st_request(m.default_site)) == m.default_settings
        @test for_request(STG.TestSiteSetting, st_request(m.other_site)) == m.other_settings
        # test_for_request_result_caching: one query per request (each request has its own)
        for req in (st_request(m.default_site), st_request(m.default_site))
            find_site(req)                                     # (force the site query beforehand)
            @test nq(() -> foreach(_ -> for_request(STG.TestSiteSetting, req), 1:4)) == 1
        end
        # test_pickle_after_lookup_via_for_request
        s = for_request(STG.TestSiteSetting, st_request(m.default_site))
        @test st_pickle(s).title == "Site title"
        # test_importantpages_object_is_pickleable
        obj = st_important_pages_site(m)
        signup_page_url = Juango.getattr(obj.page_url, "sign_up_page")
        unpickled = st_pickle(obj)
        @test Juango.getattr(unpickled.page_url, "sign_up_page") == signup_page_url
        delete!(obj)
        # test_select_related: 4 queries without select_related (the setting, then each page)
        function st_select_related_queries()
            o = st_important_pages_site(m)
            req = st_request(m.default_site)
            find_site(req)
            n = nq() do
                s = for_request(STG.ImportantPagesSiteSetting, req)
                s.sign_up_page; s.general_terms_page; s.privacy_policy_page
            end
            delete!(o)
            n
        end
        @test st_select_related_queries() == 4
        # test_select_related_use_reduces_total_queries (Wagtail sets the class's select_related: here Meta's, for a while)
        extra = Juango.modelmeta(STG.ImportantPagesSiteSetting).extra
        try
            extra[:select_related] = [:sign_up_page, :general_terms_page, :privacy_policy_page]
            @test st_select_related_queries() == 1
        finally
            delete!(extra, :select_related)
        end
        # test_get_page_url_when_settings_fetched_via_for_request: relative to the request's site, each URL once
        st_important_pages_site(m)
        req = st_request(m.default_site)
        s = for_request(STG.ImportantPagesSiteSetting, req)
        JuangoCMS.site_root_paths()                      # (force the site root paths query beforehand)
        for (field, expected) in (("sign_up_page", "/"), ("general_terms_page", "/"), ("privacy_policy_page", "http://other/"))
            n = nq() do
                @test get_page_url(s, field) == expected
                @test get_page_url(s, field) == expected                       # (called directly)
                @test Juango.getattr(s.page_url, field) == expected            # (through the shortcut)
            end
            @test n == 1          # (only the first fetches the page)
        end
        # test_get_page_url_when_for_settings_fetched_via_for_site: no request, so full URLs (two sites)
        s = for_site(STG.ImportantPagesSiteSetting, m.default_site)
        JuangoCMS.site_root_paths()
        for (field, expected) in (("sign_up_page", "http://localhost/"), ("general_terms_page", "http://localhost/"),
                                  ("privacy_policy_page", "http://other/"))
            n = nq() do
                @test get_page_url(s, field) == expected
                @test get_page_url(s, field) == expected
                @test Juango.getattr(s.page_url, field) == expected
            end
            # (Wagtail counts 2: its tests' database cache is queried for the site root paths; Juango's cache isn't a query)
            @test n == 1
        end
        # test_get_page_url_raises_attributeerror_if_attribute_name_invalid (Juango's AttributeError is an ArgumentError)
        s = get(objects(STG.ImportantPagesSiteSetting); site = m.default_site)
        @test_throws ArgumentError get_page_url(s, "not_an_attribute")
        @test_throws ArgumentError Juango.getattr(s.page_url, "not_an_attribute")
        # test_get_page_url_returns_empty_string_if_attribute_value_not_a_page
        for value in (nothing, m.default_site)
            s = get(objects(STG.ImportantPagesSiteSetting); site = m.default_site)
            Juango.instance_cache(s)[:test_attribute] = value       # (Wagtail's `settings.test_attribute = value`)
            @test get_page_url(s, "test_attribute") == ""
            @test Juango.getattr(s.page_url, "test_attribute") == ""
        end
        # test_permission_policy_registered
        @test JuangoCMS.setting_permission_policy(STG.ImportantPagesSiteSetting) isa SitePermissionPolicy
        registered = JuangoCMS.registered_setting_policy(STG.ImportantPagesSiteSetting)
        @test registered isa SitePermissionPolicy
        @test registered.model === STG.ImportantPagesSiteSetting
        # (JuangoCMS: a site setting shows as Wagtail's __str__)
        @test string(m.default_settings) == "test site setting for localhost [default]"
    end
    # test_for_request_raises_does_not_exist_when_no_site_match
    st_block() do
        st_mixin(; site = true)
        update!(objects(StSite); is_default_site = false)
        req = cms_request("/"; host = "no-site-match.example")
        @test_throws Juango.DoesNotExist for_request(STG.TestSiteSetting, req)
    end
end

# --- generic/test_model.py: GenericSettingModelTestCase ----------------------------------------------------------------

st_important_pages_generic(m) = create(STG.ImportantPagesGenericSetting; sign_up_page = m.default_site.root_page,
                                       general_terms_page = m.default_site.root_page, privacy_policy_page = m.other_site.root_page)

@testset "GenericSettingModelTestCase" begin
    st_block() do
        m = st_mixin(; site = false)
        # test_request_or_site_with_site_returns_expected_settings
        @test load_setting(STG.TestGenericSetting, m.default_site) == m.default_settings
        @test load_setting(STG.TestGenericSetting, m.other_site) == m.default_settings
        # test_request_or_site_with_request_returns_expected_settings
        @test load_setting(STG.TestGenericSetting, st_request(m.default_site)) == m.default_settings
        @test load_setting(STG.TestGenericSetting, st_request(m.other_site)) == m.default_settings
        # test_request_or_site_with_request_result_caching
        for req in (st_request(m.default_site), st_request(m.default_site))
            find_site(req)
            @test nq(() -> foreach(_ -> load_setting(STG.TestGenericSetting, req), 1:4)) == 1
        end
        # test_select_related
        st_important_pages_generic(m)
        q(f) = nq(() -> (s = load_setting(STG.ImportantPagesGenericSetting); s.sign_up_page; s.general_terms_page; s.privacy_policy_page))
        @test q(nothing) == 4
        # test_select_related_use_reduces_total_queries
        extra = Juango.modelmeta(STG.ImportantPagesGenericSetting).extra
        try
            extra[:select_related] = [:sign_up_page, :general_terms_page, :privacy_policy_page]
            @test q(nothing) == 1
        finally
            delete!(extra, :select_related)
        end
        # test_get_page_url_returns_page_urls (a generic setting has no request: full URLs)
        s = load_setting(STG.ImportantPagesGenericSetting)
        for (field, expected) in (("sign_up_page", "http://localhost/"), ("general_terms_page", "http://localhost/"),
                                  ("privacy_policy_page", "http://other/"))
            @test get_page_url(s, field) == expected
            @test Juango.getattr(s.page_url, field) == expected
        end
        # test_get_page_url_raises_attributeerror_if_attribute_name_invalid
        @test_throws ArgumentError get_page_url(s, "not_an_attribute")
        @test_throws ArgumentError Juango.getattr(s.page_url, "not_an_attribute")
        # test_get_page_url_returns_empty_string_if_attribute_value_not_a_page
        for value in (nothing, m.default_site)
            s = load_setting(STG.ImportantPagesGenericSetting)
            Juango.instance_cache(s)[:test_attribute] = value
            @test get_page_url(s, "test_attribute") == ""
            @test Juango.getattr(s.page_url, "test_attribute") == ""
        end
        # test_display_as_string
        @test string(load_setting(STG.ImportantPagesGenericSetting)) == "important pages settings"
        # test_permission_policy_registered
        @test JuangoCMS.setting_permission_policy(STG.ImportantPagesGenericSetting) isa ModelPermissionPolicy
        registered = JuangoCMS.registered_setting_policy(STG.ImportantPagesGenericSetting)
        @test registered isa ModelPermissionPolicy
        @test registered.model === STG.ImportantPagesGenericSetting
        # (JuangoCMS: load_setting makes the object when there's none, as Wagtail's _get_or_create)
        delete!(objects(STG.IconGenericSetting))
        o = load_setting(STG.IconGenericSetting)
        @test o.id !== nothing && load_setting(STG.IconGenericSetting) == o
    end
end

# --- site_specific/test_templates.py ---------------------------------------------------------------------------------

const ST_TITLE = "{{ settings.cmstests.TestSiteSetting.title }}"

@testset "TestContextProcessor (site settings)" begin
    st_block() do
        m = st_mixin(; site = true)
        # test_accessing_setting
        @test st_render(st_request(m.default_site), ST_TITLE) == m.default_settings.title
        # test_multi_site
        @test st_render(st_request(m.default_site), ST_TITLE) == m.default_settings.title
        @test st_render(st_request(m.other_site), ST_TITLE) == m.other_settings.title
        # test_model_case_insensitive
        for name in ("testsitesetting", "TESTSITESETTING", "TestSiteSetting", "tEstSiTesEttIng")
            @test st_render(st_request(m.default_site), "{{ settings.cmstests.$name.title }}") == m.default_settings.title
        end
        # test_models_cached: one query per request, however many renders
        req = st_request(m.default_site)
        find_site(req)
        get_title = "{{ settings.cmstests.testsitesetting.title }}"
        n = nq() do
            for i in 1:3
                @test st_render(req, get_title^i) == m.default_settings.title^i
            end
        end
        @test n == 1
    end
end

@testset "TestTemplateTag (site settings)" begin
    st_block() do
        m = st_mixin(; site = true)
        # test_no_context_processor
        @test st_render_ctx(ST_TITLE) == ""
        # test_get_settings_request_context: the request's site
        tag = "{% load cms_settings_tags %}"
        @test st_render_ctx(tag * "{% get_settings %}{{ settings.cmstests.testsitesetting.title }}",
                            Dict{String,Any}("request" => st_request(m.other_site))) == m.other_settings.title
        # test_get_settings_request_context_use_default: the default site, whatever the request's
        @test st_render_ctx(tag * "{% get_settings use_default_site=True %}{{ settings.cmstests.testsitesetting.title }}",
                            Dict{String,Any}("request" => st_request(m.other_site))) == m.default_settings.title
        # test_get_settings_use_default
        @test st_render_ctx(tag * "{% get_settings use_default_site=True %}{{ settings.cmstests.testsitesetting.title }}") ==
              m.default_settings.title
        # test_get_settings_no_request_no_default (Wagtail's RuntimeError: an ErrorException)
        @test_throws ErrorException st_render_ctx(tag * "{% get_settings %}{{ settings.cmstests.testsitesetting.title }}")
        # test_get_settings_variable_assignment_request_context
        ctx = Dict{String,Any}("request" => st_request(m.other_site))
        @test st_render_ctx(tag * "{% get_settings as wagtail_settings %}{{ wagtail_settings.cmstests.testsitesetting.title }}", ctx) ==
              m.other_settings.title
        @test st_render_ctx(tag * "{% get_settings as wagtail_settings %}{{ settings.cmstests.testsitesetting.title }}", ctx) == ""
        # test_get_settings_variable_assignment_use_default
        @test st_render_ctx(tag * "{% get_settings use_default_site=True as wagtail_settings %}{{ wagtail_settings.cmstests.testsitesetting.title }}") ==
              m.default_settings.title
        # (JuangoCMS: a model that isn't a registered setting is an error, as Wagtail's RuntimeError)
        @test_throws ErrorException st_render(st_request(m.default_site), "{{ settings.cmstests.SimplePage.title }}")
    end
end
# (TestSiteSettingsJinja: left out, Juango has one template engine)

# --- generic/test_templates.py ---------------------------------------------------------------------------------------

@testset "GenericSettingContextProcessorTestCase" begin
    st_block() do
        m = st_mixin(; site = false)
        # test_accessing_setting
        @test st_render(st_request(m.default_site), "{{ settings.cmstests.TestGenericSetting.title }}") == m.default_settings.title
        # test_model_case_insensitive
        for name in ("testgenericsetting", "TESTGENERICSETTING", "TestGenericSetting", "tEstgEnerICsEttIng")
            @test st_render(st_request(m.default_site), "{{ settings.cmstests.$name.title }}") == m.default_settings.title
        end
        # test_models_cached
        req = st_request(m.default_site)
        find_site(req)
        get_title = "{{ settings.cmstests.testgenericsetting.title }}"
        n = nq() do
            for i in 1:3
                @test st_render(req, get_title^i) == m.default_settings.title^i
            end
        end
        @test n == 1
    end
end

@testset "GenericSettingTemplateTagTestCase" begin
    st_block() do
        m = st_mixin(; site = false)
        tag = "{% load cms_settings_tags %}"
        # test_no_context_processor
        @test st_render_ctx("{{ settings.cmstests.TestGenericSetting.title }}") == ""
        # test_get_settings_request_context
        @test st_render_ctx(tag * "{% get_settings %}{{ settings.cmstests.testgenericsetting.title }}",
                            Dict{String,Any}("request" => st_request(m.default_site))) == m.default_settings.title
        # test_get_settings_no_request: a generic setting needs no request
        @test st_render_ctx(tag * "{% get_settings %}{{ settings.cmstests.testgenericsetting.title }}") == m.default_settings.title
        # test_get_settings_variable_assignment_request_context
        ctx = Dict{String,Any}("request" => st_request(m.default_site))
        @test st_render_ctx(tag * "{% get_settings as wagtail_settings %}{{ wagtail_settings.cmstests.testgenericsetting.title }}", ctx) ==
              m.default_settings.title
        @test st_render_ctx(tag * "{% get_settings as wagtail_settings %}{{ settings.cmstests.testgenericsetting.title }}", ctx) == ""
    end
end
# (GenericSettingJinjaContextProcessorTestCase: left out, Juango has one template engine)

# --- site_specific/test_forms.py: TestSiteSwitchFormOrdering -----------------------------------------------------------

@testset "TestSiteSwitchFormOrdering" begin
    st_block() do
        root_page = st_home()
        delete!(objects(StSite))                           # (drop the initial site)
        site_1 = create(StSite; hostname = "charly.com", root_page = root_page)
        site_2 = create(StSite; hostname = "bravo.com", root_page = root_page, is_default_site = true)
        site_3 = create(StSite; hostname = "alfa.com", site_name = "AAA Website", root_page = root_page)
        site_4 = create(StSite; hostname = "alfa.com", port = 5678, root_page = root_page)
        # test_site_order_by_site_name_and_hostname
        choices = [(o["value"], o["label"]) for o in JuangoCMS.site_switch_options(site_1, STG.TestSiteSetting, objects(StSite))]
        @test choices == [("/admin/settings/cmstests/testsitesetting/$(site_3.id)/", "AAA Website"),
                          ("/admin/settings/cmstests/testsitesetting/$(site_4.id)/", "alfa.com:5678"),
                          ("/admin/settings/cmstests/testsitesetting/$(site_2.id)/", "bravo.com [default]"),
                          ("/admin/settings/cmstests/testsitesetting/$(site_1.id)/", "charly.com")]
    end
end

# --- register_setting where the model is defined, in a precompiled package (#442) ----------------------------------------

@testset "register_setting at the model's definition, in a precompiled package" begin
    # (as django_app_loading.jl's register_package! test: recorded as if precompiling, the registration then lost)
    m = Module(:RzSettingPkg)
    Core.eval(m, :(using Juango, JuangoCMS))
    Core.eval(m, :(@model struct RzPkgSetting <: JuangoCMS.BaseGenericSetting
        title = CharField(max_length = 10)
        Meta(app_label = "cmstests", table = "cmstests_rzpkgsetting")
    end))
    T = m.RzPkgSetting
    Juango.RECORD_ALWAYS[] = true
    try
        Core.eval(m, :(register_setting(RzPkgSetting; icon = "tag", order = 5)))
    finally
        Juango.RECORD_ALWAYS[] = false
    end
    try
        @test JuangoCMS.is_registered_setting(T)
        recs = [r for r in getfield(m, Juango.PACKAGE_RECORD) if r[1] === :cms_setting]
        @test length(recs) == 1 && recs[1][2] === T
        JuangoCMS.unregister_setting(T)
        @test !JuangoCMS.is_registered_setting(T)
        Juango.register_package!(m)                       # (the package's __init__, as it loads)
        @test JuangoCMS.is_registered_setting(T)
        e = JuangoCMS.SETTING_ENTRIES[T]
        @test e.icon == "tag" && e.menu_kw[:order] == 5
        Juango.register_package!(m)                       # (again: still one registration)
        @test count(x -> x === T, JuangoCMS.SETTING_MODELS) == 1
        # (outside a precompiling package, nothing is recorded)
        JuangoCMS.unregister_setting(T)
        register_setting(T)
        @test length([r for r in getfield(m, Juango.PACKAGE_RECORD) if r[1] === :cms_setting]) == 1
    finally
        JuangoCMS.unregister_setting(T)
        Juango.unregister_model!(T)
    end
end
