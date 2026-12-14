# Snippets: a SnippetViewSet's options (src/admin/viewsets.jl, snippets.jl), with part of Wagtail's
# wagtail/snippets/tests/test_viewset.py ported: pagination, ordering, the custom permission policy, the menu item and
# the custom queryset. Wagtail's test classes are the testsets, their test methods comments. Filtersets, list export,
# custom templates, the inspect view's configuration, path converters and viewset groups are in cms_viewset_features.jl.
# julia --project=test lib/JuangoCMS/test/cms_snippets_viewset.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

@testset "TestIncorrectRegistration" begin
    # test_no_model_set_or_passed (a SnippetViewSet always has its model: registering one twice is the error here)
    @test_throws Juango.ImproperlyConfigured register_snippet(snippet_viewset(CT.Advert))
end

@testset "TestPagination" begin
    sn_block() do
        c, _ = sn_login()
        for i in 0:31
            create(ST.FullFeaturedSnippet; text = "Snippet $i")
            create(CT.Advert; text = "Snippet $i")
        end
        # test_default_list_pagination
        list_url = sn_url(CT.Advert, "list")
        h = sn_html(get(c, list_url))
        @test count(objects(CT.Advert)) == 32
        @test occursin("Page 1 of 2", h) && occursin("Next", h) && occursin(list_url * "?p=2", h)
        # test_custom_list_pagination
        list_url = sn_url(ST.FullFeaturedSnippet, "list")
        h = sn_html(get(c, list_url))
        @test occursin("Page 1 of 7", h) && occursin("Next", h) && occursin(list_url * "?p=2", h)
        # test_default_chooser_pagination
        h = sn_json(get(c, JuangoCMS.chooser_url(snippet_viewset(CT.Advert), "choose")))["html"]
        @test occursin("Page 1 of 4", h) && occursin("Next", h)
        @test occursin(JuangoCMS.chooser_url(snippet_viewset(CT.Advert), "choose_results") * "?p=2", h)
        # test_custom_chooser_pagination
        vs = snippet_viewset(ST.FullFeaturedSnippet)
        h = sn_json(get(c, JuangoCMS.chooser_url(vs, "choose")))["html"]
        @test occursin("Page 1 of 3", h) && occursin("Next", h) && occursin(JuangoCMS.chooser_url(vs, "choose_results") * "?p=2", h)
        @test startswith(JuangoCMS.chooser_url(vs, "choose"), "/admin/choose/wisely/")
    end
end

@testset "TestCustomOrdering" begin
    sn_block() do
        c, _ = sn_login()
        for t in ("CCCCCCCCCC", "AAAAAAAAAA", "DDDDDDDDDD", "BBBBBBBBBB")
            create(ST.FullFeaturedSnippet; text = t)
        end
        # test_index_view_order
        r = get(c, sn_url(ST.FullFeaturedSnippet, "list"))
        @test isempty(Juango.modelmeta(ST.FullFeaturedSnippet).ordering)
        @test [o.text for o in r.context["page_obj"].object_list] == ["AAAAAAAAAA", "BBBBBBBBBB", "CCCCCCCCCC", "DDDDDDDDDD"]
    end
end

@testset "TestCustomQuerySet" begin
    sn_block() do
        c, _ = sn_login()
        create(ST.FullFeaturedSnippet; text = "Visible")
        create(ST.FullFeaturedSnippet; text = "[HIDDEN] snippet")
        # test_index_view_queryset (the viewset's get_queryset)
        r = get(c, sn_url(ST.FullFeaturedSnippet, "list"))
        @test [o.text for o in r.context["page_obj"].object_list] == ["Visible"]
    end
end

@testset "TestCustomPermissionPolicy" begin
    sn_block() do
        c, u = sn_login()
        obj = create(ST.FullFeaturedSnippet; text = "Hello World")
        # test_get_edit_view_not_allowed
        @test get(c, sn_url(ST.FullFeaturedSnippet, "edit", obj)).status == 200
        u.first_name = "[FORBIDDEN]"
        u.last_name = "Joe"
        save!(u)
        @test u.is_superuser && Juango.get_full_name(u) == "[FORBIDDEN] Joe"
        # (the base policy's instances_user_has_permission_for on a policy type with no `model` field, #446)
        pol = snippet_viewset(ST.FullFeaturedSnippet).permission_policy
        @test JuangoCMS.policy_model(pol) === ST.FullFeaturedSnippet
        @test isempty(collect(instances_user_has_permission_for(pol, reload_user(u), "change")))
        @test sn_redirects(get(c, sn_url(ST.FullFeaturedSnippet, "edit", obj)), reverse_url("cmsadmin:home"))
        u.first_name = "Allowed"
        save!(u)
        @test [o.text for o in instances_user_has_permission_for(pol, reload_user(u), "change")] == ["Hello World"]
        # test_registered_policy (no policy registry: the viewset's)
        @test snippet_viewset(ST.FullFeaturedSnippet).permission_policy isa ST.FullFeaturedPermissionPolicy
    end
end

@testset "TestMenuItemRegistration" begin
    sn_block() do
        _, u = sn_login()
        req = cms_request("/")
        req.user = reload_user(u)
        items = JuangoCMS.admin_menu_items(req)
        # test_add_to_admin_menu (the FullFeaturedSnippet's own item, with its label, name, icon and order)
        it = only(i for i in items if i["name"] == "fullfeatured")
        @test it["label"] == "Full-Featured MenuItem" && it["icon_name"] == "cog"
        @test it["url"] == sn_url(ST.FullFeaturedSnippet, "list")
        # (its order: after the Snippets item, menu_order = 999999)
        @test findfirst(i -> i["name"] == "fullfeatured", items) > findfirst(i -> i["name"] == "snippets", items)
        # test_not_in_snippets_index (a model with its own menu item isn't in the snippets' listing)
        @test !(ST.FullFeaturedSnippet in JuangoCMS.snippet_models_for_index_view())
        @test CT.Advert in JuangoCMS.snippet_models_for_index_view()
        # (test_group_*: no viewset groups; test_settings_menu: no settings menu)
    end
end
