# Choosing where to create a page of a type (src/admin/choose_parent.jl), with Wagtail's tests ported:
# wagtail/admin/tests/pages/test_parent_page_chooser_view.py's TestGenericParentPageChooserView and
# TestGenericParentPageChooserViewWithLocale (with their parents' tests: JuangoCMS has the generic view,
# cmsadmin:choose_parent, and no PageListingViewSet, so the "event_pages" variants are the same tests). Wagtail's tests
# that mock EventPage.allowed_parent_page_models() to [EventIndex] use a page type of their own here whose parent types are
# [EventIndex] (Julia can't patch a method without redefining it). Helpers are named hl_.
# julia --project=test lib/JuangoCMS/test/cms_choose_parent.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))

module HlChooseTests
using Juango, JuangoCMS
import ..CmsTests
# (EventPage with allowed_parent_page_models() == [EventIndex], as Wagtail's tests mock it)
@model struct HlEventIndexChild <: Page
    Meta(app_label = "cmstests", table = "cmstests_hl_eventindexchild", verbose_name = "event page",
         parent_page_types = [CmsTests.EventIndex])
end
end # module HlChooseTests

redirect_stdout(devnull) do
    Juango.sync_models!(Any[HlChooseTests.HlEventIndexChild]); append!(PORT_MODELS, Any[HlChooseTests.HlEventIndexChild])
end
push!(CMS_EXTRA_TYPES, HlChooseTests.HlEventIndexChild)

hl_choose_url(T) = reverse_url("cmsadmin:choose_parent"; app = Juango.modelmeta(T).app, model = lowercase(string(nameof(T))))
hl_add_url(T, parent_id) = reverse_url("cmsadmin:add"; app = Juango.modelmeta(T).app, model = lowercase(string(nameof(T))), parent_page_id = parent_id)
hl_redirects(r, url) = r.status == 302 && Juango.getheader(r, "Location") == url
"Wagtail's TestParentPageChooserView setUp: the superuser logged in."
hl_choose_login() = (c = Client(); u = cms_login(c); (c, u))
"Make the user a non-superuser in a new group with the editor's access (Wagtail's `test_group`)."
function hl_demote!(c, user)
    test_group = create(Juango.Group; name = "cmstest test_group")
    Juango.add!(test_group.permissions, get(objects(Juango.Permission); codename = "access_admin"))
    user.is_superuser = false
    save!(user)
    Juango.add!(user.groups, test_group)
    force_login!(c, reload_user(user))
    test_group
end

@testset "TestGenericParentPageChooserView" begin
    cms_block() do
        c, user = hl_choose_login()
        view_url = hl_choose_url(CT.EventPage)
        # test_get_page_parent_chooser (Wagtail's breadcrumbs start at the type's usage view: JuangoCMS has none)
        r = get(c, view_url)
        @test r.status == 200
        @test "cms/admin/pages/choose_parent.html" in r.templates
        crumbs = r.context["breadcrumbs"]
        @test [(b["url"], b["title"], b["sublabel"]) for b in crumbs] == [("", "Choose parent", "Event page")]

        # test_parent_chooser_redirect
        parent_page = first(order_by(objects(Page), "path"))
        r = post(c, view_url; data = Dict("parent_page" => string(parent_page.pk)))
        @test hl_redirects(r, hl_add_url(CT.EventPage, parent_page.pk))
        another_parent = first(get_children(parent_page))
        r = post(c, view_url; data = Dict("parent_page" => string(another_parent.pk)))
        @test hl_redirects(r, hl_add_url(CT.EventPage, another_parent.pk))

        # test_no_parent_selected
        r = post(c, view_url)
        @test r.status == 200
        @test assert_contains(r, "<p class=\"error-message\">This field is required.</p>"; html = true)

        # test_choosing_parent_with_unsupported_subpage_type
        page_with_limited_subtypes = add_child!(parent_page, CT.BusinessIndex(; title = "EventPage unsupported"))
        r = post(c, view_url; data = Dict("parent_page" => string(page_with_limited_subtypes.pk)))
        @test r.status == 200
        @test occursin("You cannot create a page of type &quot;Event page&quot; under &quot;$(JuangoCMS.admin_display_title(page_with_limited_subtypes))&quot;.", text(r))
    end
    cms_block() do
        # test_user_no_add_subpage_permission
        c, user = hl_choose_login()
        view_url = hl_choose_url(CT.EventPage)
        parent_page = first(order_by(objects(Page), "path"))
        page_with_add_permission = add_child!(parent_page, Page(; title = "Page not to be selected"))
        page_with_no_permission = add_child!(parent_page, Page(; title = "Page to be selected"))
        test_group = hl_demote!(c, user)
        grant_page_permission!(test_group, page_with_add_permission, "add")
        r = post(c, view_url; data = Dict("parent_page" => string(page_with_no_permission.pk)))
        @test r.status == 200
        @test occursin("You do not have permission to create a page under &quot;$(JuangoCMS.admin_display_title(page_with_no_permission))&quot;.", text(r))
        r = post(c, view_url; data = Dict("parent_page" => string(page_with_add_permission.pk)))
        @test hl_redirects(r, hl_add_url(CT.EventPage, page_with_add_permission.pk))
    end
    cms_block() do
        # test_skip_if_only_one_valid_parent (EventPage's parents mocked to [EventIndex]: a type whose parent types are those)
        c, _ = hl_choose_login()
        @test count(objects(CT.EventIndex)) == 1
        @test JuangoCMS.allowed_parent_page_models(HlChooseTests.HlEventIndexChild) == Any[CT.EventIndex]
        r = get(c, hl_choose_url(HlChooseTests.HlEventIndexChild))
        @test hl_redirects(r, hl_add_url(HlChooseTests.HlEventIndexChild, first(objects(CT.EventIndex)).pk))
    end
    cms_block() do
        # test_skip_if_user_only_has_permission_for_one_parent
        c, user = hl_choose_login()
        view_url = hl_choose_url(CT.EventPage)
        test_group = hl_demote!(c, user)
        parent_page = first(order_by(filter(objects(CT.SimplePage); numchild = 0), "path"))
        grant_page_permission!(test_group, parent_page, "add")
        r = get(c, view_url)
        @test hl_redirects(r, hl_add_url(CT.EventPage, parent_page.pk))
    end
end

@testset "TestGenericParentPageChooserViewWithLocale" begin
    T = HlChooseTests.HlEventIndexChild          # (the mocked EventPage)
    "Its setUp: French, and the event index copied into it (with its parents)."
    function hl_locale_setup()
        c, user = hl_choose_login()
        fr_locale = create(Locale; language_code = "fr")
        en_event_index = first(objects(CT.EventIndex))
        fr_event_index = copy_for_translation(en_event_index, fr_locale; copy_parents = true)
        (; c, user, fr_locale, en_event_index, fr_event_index)
    end
    tr_block(; WAGTAIL_I18N_ENABLED = true) do
        s = hl_locale_setup()
        c = s.c
        view_url = hl_choose_url(T)
        # test_skip_if_only_one_valid_parent_with_locale_filter
        @test hl_redirects(get(c, view_url * "?locale=fr"), hl_add_url(T, s.fr_event_index.pk))
        # test_skip_if_only_one_valid_parent_with_default_locale
        @test hl_redirects(get(c, view_url), hl_add_url(T, s.en_event_index.pk))
        # test_invalid_locale_returns_404
        @test get(c, view_url * "?locale=invalid").status == 404
        # test_form_submission_with_locale
        r = post(c, view_url * "?locale=fr"; data = Dict("parent_page" => string(s.fr_event_index.pk)))
        @test hl_redirects(r, hl_add_url(T, s.fr_event_index.pk))
        # test_locale_param_ignored_when_i18n_disabled (two event indexes, one in each locale: the chooser shows)
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            r = get(c, view_url * "?locale=fr")
            @test r.status == 200 && "cms/admin/pages/choose_parent.html" in r.templates
        end
        # test_show_chooser_when_multiple_parents_in_same_locale
        root_page = get(objects(Page); depth = 1)
        add_child!(root_page, CT.EventIndex(; title = "Second Events", slug = "second-events"))
        r = get(c, view_url * "?locale=en")
        @test r.status == 200 && "cms/admin/pages/choose_parent.html" in r.templates
    end
end
