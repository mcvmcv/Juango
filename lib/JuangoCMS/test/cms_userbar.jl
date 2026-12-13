# The userbar (src/admin/userbar.jl, `{% wagtailuserbar %}`) and the dashboard's site summary (src/admin/site_summary.jl),
# with Wagtail's own tests ported: wagtail/admin/tests/test_userbar.py (TestUserbarTag, TestUserbarInPageServe,
# TestUserbarAddLink, TestUserbarComponent), test_site_summary.py, wagtail/images/tests/test_site_summary.py and
# wagtail/documents/tests/test_site_summary.py, and the userbar parts of test_preview.py. Left out: Wagtail's
# accessibility checker (ContentCheckerItem: TestContentCheckerConfig, TestUserbarHooksForChecksPanel and the "Checks"
# item of each list, so the lists here have one item fewer), its static files (JuangoCMS's userbar has its styles and
# script inline: the CSS and JS links' assertions), items' Media, its icons, the query counts, and the userbar in the
# user's preferred admin language (JuangoCMS has no translations of its own).
# julia --project=test lib/JuangoCMS/test/cms_userbar.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

ed_ub_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"Wagtail's TestUserbarTag.dummy_request: a GET of / with a user, maybe a preview (of the editor's form), in the panel, of a revision."
function ed_ub_request(user = nothing; is_preview = false, in_preview_panel = false, revision_id = nothing, is_editing = false)
    req = JuangoCMS.get_dummy_request()
    req.user = something(user, Juango.AnonymousUser())
    is_preview && (req.meta[:cms_is_preview] = true)
    is_editing && (req.meta[:cms_is_editing] = true)
    in_preview_panel && (req.meta[:cms_in_preview_panel] = true)
    revision_id === nothing || (req.meta[:cms_revision_id] = revision_id)
    req
end
ed_ub_render(src, ctx, req = nothing) = string(Juango.render(Juango.Template(src), Dict{String,Any}(ctx); request = req))
const ED_UB_TAG = "{% load wagtailuserbar %}{% wagtailuserbar %}"
"The userbar's `<template id=\"wagtail-userbar-template\">`'s content."
ed_ub_template(html) = (m = match(r"<template id=\"wagtail-userbar-template\">(.*)</template>\s*<wagtail-userbar>"s, html); m === nothing ? nothing : m[1])
"The links of the userbar's items: (href, text)."
ed_ub_links(html) = [(m[1], strip(replace(m[2], r"<[^>]*>" => ""))) for m in eachmatch(r"<li class=\"w-userbar__item\"[^>]*>\s*<a href=\"([^\"]*)\"[^>]*>(.*?)</a>"s, html)]
ed_ub_items(html) = length(collect(eachmatch(r"<li\b", something(ed_ub_template(html), ""))))
ed_ub_link(html, href) = (i = findfirst(l -> l[1] == href, ed_ub_links(something(ed_ub_template(html), ""))); i === nothing ? nothing : ed_ub_links(ed_ub_template(html))[i][2])

# --- test_userbar.py ---------------------------------------------------------------------------------------------------

@testset "wagtail test_userbar: TestUserbarTag" begin
    cms_block() do
        user = cms_user("test@email.com"; superuser = true)
        homepage = get(objects(Page); id = 2)
        parent_page = get_parent(homepage)
        # test_userbar_tag (its links' and scripts' URLs: no static files, see the top)
        content = ed_ub_render(ED_UB_TAG, Dict("page" => homepage), ed_ub_request(user))
        @test occursin("<!-- JuangoCMS user bar embed code -->", content) && ed_ub_template(content) !== nothing
        # test_userbar_does_not_break_without_request
        @test ed_ub_render("{% load wagtailuserbar %}{% wagtailuserbar %}boom", Dict{String,Any}()) == "boom"
        # test_userbar_tag_self
        @test occursin("<!-- JuangoCMS user bar embed code -->", ed_ub_render(ED_UB_TAG, Dict("self" => homepage), ed_ub_request(user)))
        # test_userbar_tag_anonymous_user
        @test ed_ub_render(ED_UB_TAG, Dict("page" => homepage), ed_ub_request()) == ""
        # test_userbar_tag_no_page
        content = ed_ub_render(ED_UB_TAG, Dict{String,Any}(), ed_ub_request(user))
        @test occursin("<!-- JuangoCMS user bar embed code -->", content)
        @test ed_ub_link(content, "//localhost" * ed_ub_url("home")) == "Go to JuangoCMS admin"
        # test_edit_and_explore_links, test_userbar_edit_and_explore_menu_in_previews
        for preview in (false, true)
            content = ed_ub_render(ED_UB_TAG, Dict("page" => homepage), ed_ub_request(user; is_preview = preview))
            @test ed_ub_link(content, "//localhost" * ed_ub_url("edit"; page_id = homepage.id)) == "Edit this page"
            @test ed_ub_link(content, "//localhost" * ed_ub_url("explore"; parent_page_id = parent_page.id)) == "Show in Explorer"
        end
        # test_userbar_edit_menu_not_in_preview
        content = ed_ub_render(ED_UB_TAG, Dict("page" => homepage), ed_ub_request(user; is_preview = true, is_editing = true))
        @test occursin("<!-- JuangoCMS user bar embed code -->", content)
        @test !occursin("Edit this page", content) && !occursin(ed_ub_url("edit"; page_id = homepage.id), content)
        @test ed_ub_link(content, "//localhost" * ed_ub_url("explore"; parent_page_id = parent_page.id)) == "Show in Explorer"
        # test_userbar_hidden_in_preview_panel
        content = ed_ub_render(ED_UB_TAG, Dict("page" => homepage), ed_ub_request(user; is_preview = true, in_preview_panel = true))
        aside = match(r"<aside\b[^>]*>", ed_ub_template(content)).match
        @test occursin(r"\shidden[\s>]", aside) && occursin("aria-labelledby=\"wagtail-userbar-trigger\"", aside)
        m = match(r"<button\b[^>]*id=\"wagtail-userbar-trigger\"[^>]*>(.*?)</button>"s, content)
        @test m !== nothing && strip(replace(m[1], r"<[^>]*>" => "")) == "View JuangoCMS quick actions"
    end
end

@testset "wagtail test_userbar: TestUserbarInPageServe, TestUserbarAddLink" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        homepage = specific(get(objects(Page); id = 2))
        page = add_child!(homepage, CT.SimplePage(; title = "Rendang", content = "Enak", live = true))
        req = JuangoCMS.get_dummy_request(; site = first(objects(JuangoCMS.Site)))
        req.user = user
        # test_userbar_rendered
        r = Juango.render_response!(JuangoCMS.serve(page, req))
        @test r.status == 200 && occursin("<template id=\"wagtail-userbar-template\">", text(r))
        # test_userbar_anonymous_user_cannot_see
        req.user = Juango.AnonymousUser()
        r = Juango.render_response!(JuangoCMS.serve(page, req))
        @test r.status == 200 && !occursin("<template id=\"wagtail-userbar-template\">", text(r))
        req.user = user
        # test_construct_wagtail_userbar_hook_passes_page
        seen = Any[]
        with_hook("construct_wagtail_userbar", (request, items, p) -> push!(seen, p)) do
            Juango.render_response!(JuangoCMS.serve(page, req))
        end
        @test length(seen) == 1 && seen[1] == page
        # (test_userbar_rendered_in_*_language: see the top)
        # TestUserbarAddLink: test_page_allowing_subpages
        event_index = specific(page_at("/home/events/"))
        r = Juango.render_response!(JuangoCMS.serve(event_index, req))
        @test r.status == 200
        expected_url = ed_ub_url("add_subpage"; parent_page_id = event_index.id)
        @test occursin("<a href=\"//localhost$expected_url\" target=\"_parent\" role=\"menuitem\">Add a child page</a>", text(r))
        # test_page_disallowing_subpages
        business_index = add_child!(page_at("/home/"), CT.BusinessIndex(; title = "Business", live = true))
        business_child = add_child!(business_index, CT.BusinessChild(; title = "Business Child", live = true))
        content = JuangoCMS.render_userbar(req, business_child)
        @test !occursin(ed_ub_url("add_subpage"; parent_page_id = business_child.id), content)
        @test occursin(ed_ub_url("edit"; page_id = business_child.id), content)
    end
end

@testset "wagtail test_userbar: TestUserbarComponent" begin
    cms_block() do
        user = cms_user("test@email.com"; superuser = true)
        homepage = get(objects(Page); id = 2)
        parent_page = get_parent(homepage)
        admin_url = "//localhost" * ed_ub_url("home")
        # test_render_anonymous_user (the admin item, without the checker)
        rendered = JuangoCMS.render_userbar(ed_ub_request(), nothing)
        @test ed_ub_items(rendered) == 1 && ed_ub_links(ed_ub_template(rendered)) == [(admin_url, "Go to JuangoCMS admin")]
        # test_render_no_request: WAGTAILADMIN_BASE_URL
        override_settings(; WAGTAILADMIN_BASE_URL = "http://testserver") do
            rendered = JuangoCMS.render_userbar(nothing, nothing)
            @test occursin("data-wagtail-userbar-origin=\"http://testserver\"", rendered)
            @test ed_ub_items(rendered) == 1 && ed_ub_links(ed_ub_template(rendered)) == [("http://testserver" * ed_ub_url("home"), "Go to JuangoCMS admin")]
        end
        # test_render_minimal
        rendered = JuangoCMS.render_userbar(ed_ub_request(user), nothing)
        @test occursin("data-wagtail-userbar-origin=\"//localhost\"", rendered)
        @test ed_ub_items(rendered) == 1 && ed_ub_links(ed_ub_template(rendered)) == [(admin_url, "Go to JuangoCMS admin")]
        # test_render_with_page
        rendered = JuangoCMS.render_userbar(ed_ub_request(user), homepage)
        @test [l[1] for l in ed_ub_links(ed_ub_template(rendered))] ==
              ["//localhost" * u for u in (ed_ub_url("home"), ed_ub_url("explore"; parent_page_id = parent_page.id),
                                          ed_ub_url("edit"; page_id = homepage.id), ed_ub_url("add_subpage"; parent_page_id = homepage.id))]
        # test_render_without_request_and_admin_base_url_setting
        override_settings(; WAGTAILADMIN_BASE_URL = nothing) do
            rendered = JuangoCMS.render_userbar(nothing, nothing)
            @test occursin("data-wagtail-userbar-origin=\"\"", rendered)
            @test ed_ub_links(ed_ub_template(rendered)) == [(ed_ub_url("home"), "Go to JuangoCMS admin")]
        end
        # (a revision's preview: the page's links, without adding a child page)
        rendered = JuangoCMS.render_userbar(ed_ub_request(user; is_preview = true, revision_id = 1), homepage)
        @test length(ed_ub_links(ed_ub_template(rendered))) == 3
        # test_component_item
        with_hook("construct_wagtail_userbar", (request, items, page) -> push!(items, "<li><a href='#test-item'>Test item</a></li>")) do
            @test occursin("<a href='#test-item'>Test item</a>", ed_ub_template(JuangoCMS.render_userbar(ed_ub_request(user), homepage)))
        end
        # (test_component_item_with_media: no Media, see the top)
    end
end

@testset "wagtail test_preview: the userbar in previews" begin
    cms_block() do
        c = Client(); user = cms_login(c)
        event_page = page_at("/home/events/christmas/")
        # test_preview_on_edit_with_incorrect_site_hostname's userbar (relative links: the request's host)
        url = ed_ub_url("preview_on_edit"; page_id = event_page.id)
        data = Dict{String,Any}("title" => "Beach party", "slug" => "beach-party", "date_from" => "2017-08-01", "audience" => "public",
                                "location" => "the beach", "cost" => "six squid")
        for n in ("carousel_items", "speakers", "related_links", "head_counts"), k in ("TOTAL_FORMS", "INITIAL_FORMS")
            data["$n-$k"] = "0"
        end
        @test Juango.JSON.parse(text(post(c, url, data)))["is_valid"] == true
        r = get(c, url)
        @test r.status == 200 && occursin("<wagtail-userbar>", text(r)) && ed_ub_template(text(r)) !== nothing
        @test any(l -> endswith(l[1], ed_ub_url("home")), ed_ub_links(ed_ub_template(text(r))))
        @test !occursin("Edit this page", ed_ub_template(text(r)))                 # (a preview of the form)
        # (in the preview panel: hidden)
        r = get(c, url * "?in_preview_panel=true")
        @test occursin(r"<aside hidden", text(r))
        # (a draft's preview: the edit link)
        @test occursin("Edit this page", text(get(c, ed_ub_url("view_draft"; page_id = event_page.id))))
    end
end

# --- test_site_summary.py ------------------------------------------------------------------------------------------------

ed_ss_summary(req, T) = JuangoCMS.render_summary_item(T(req))
function ed_ss_request(user)
    req = JuangoCMS.get_dummy_request()
    req.user = user
    req
end

@testset "wagtail test_site_summary: TestPagesSummary" begin
    cms_block(; fixture = false) do
        # (the migrations' root, home page and site, as Wagtail's tests start with)
        wagtail_root = Juango.add_root!(Page; title = "Root", slug = "root", live = true)
        home = add_child!(wagtail_root, Page(; title = "Welcome to your new Wagtail site!", slug = "home", live = true))
        create(JuangoCMS.Site; hostname = "localhost", port = 80, root_page = home, is_default_site = true)
        test_page = add_child!(wagtail_root, CT.SimplePage(; title = "test", slug = "test", content = "test"))
        test_page_group = create(Juango.Group; name = "cmstest Test page")
        user = cms_user("test@email.com"; superuser = true)
        req = ed_ss_request(user)
        links_to(id) = occursin(ed_ub_url("explore"; parent_page_id = id), ed_ss_summary(req, JuangoCMS.PagesSummaryItem))
        # test_user_with_page_permissions_is_shown_panel
        @test JuangoCMS.is_shown(JuangoCMS.PagesSummaryItem(req))
        # test_single_site_summary_links_to_site_root
        @test count(objects(JuangoCMS.Site)) == 1
        @test links_to(first(objects(JuangoCMS.Site)).root_page_id)
        # test_multiple_sites_summary_links_to_wagtail_root
        foo = create(JuangoCMS.Site; hostname = "foo.com", root_page = wagtail_root)
        @test links_to(wagtail_root.id)
        Juango.delete!(foo)
        # test_summary_includes_page_count_without_wagtail_root
        @test occursin("$(count(objects(Page)) - 1) Pages", ed_ss_summary(req, JuangoCMS.PagesSummaryItem))
        # test_user_with_no_page_permissions_is_not_shown_panel
        update!(filter(objects(Juango.User); id = user.id); is_superuser = false)
        user = get(objects(Juango.User); id = user.id)
        req = ed_ss_request(user)
        @test !JuangoCMS.is_shown(JuangoCMS.PagesSummaryItem(req))
        # test_user_with_limited_page_permissions
        Juango.add!(user.groups, test_page_group)
        for permission in ("add", "change", "publish", "bulk_delete", "lock", "unlock")
            gpp = grant_page_permission!(test_page_group, test_page, permission)
            u = get(objects(Juango.User); id = user.id)
            req = ed_ss_request(u)
            @test links_to(test_page.id)
            @test occursin("1 Page ", ed_ss_summary(req, JuangoCMS.PagesSummaryItem))
            Juango.delete!(filter(objects(GroupPagePermission); group = test_page_group))
        end
        # test_no_sites_summary_links_to_wagtail_root
        update!(filter(objects(Juango.User); id = user.id); is_superuser = true)
        req = ed_ss_request(get(objects(Juango.User); id = user.id))
        Juango.delete!(objects(JuangoCMS.Site))
        @test links_to(wagtail_root.id)
        # test_summary_shows_zero_pages_if_none_exist_except_wagtail_root
        for p in collect(order_by(filter(objects(Page); depth = 2), "-path"))
            delete_page!(p)
        end
        @test occursin("0 Pages", ed_ss_summary(req, JuangoCMS.PagesSummaryItem))
    end
end

@testset "wagtail images/documents test_site_summary: TestImagesSummary, TestDocumentsSummary" begin
    for (T, policy_model, make, label) in ((JuangoCMS.ImagesSummaryItem, get_image_model(), (; kw...) -> create(get_image_model(); file = "x.png", width = 1, height = 1, kw...), "Images"),
                                           (JuangoCMS.DocumentsSummaryItem, Document, (; kw...) -> create(Document; file = "x.pdf", kw...), "Documents"))
        cms_block(; fixture = false) do
            root_collection = something(first(filter(objects(Collection); depth = 1)), Juango.add_root!(Collection; name = "Root"))
            birds_collection = add_child!(root_collection, Collection(; name = "Birds"))
            m = lowercase(string(nameof(policy_model)))
            changers = create(Juango.Group; name = "cmstest changers")
            grant_collection_permission!(changers, root_collection, "change_$m"; model = policy_model)
            adders = create(Juango.Group; name = "cmstest bird adders")
            grant_collection_permission!(adders, birds_collection, "add_$m"; model = policy_model)
            choosers = create(Juango.Group; name = "cmstest bird choosers")
            grant_collection_permission!(choosers, birds_collection, "choose_$m"; model = policy_model)
            superuser = cms_user("cmstest-admin"; superuser = true)
            bird_adder = cms_user("cmstest-editor"; groups = ["cmstest bird adders"])
            bird_chooser = cms_user("cmstest-other"; groups = ["cmstest bird choosers"])
            make(; title = "birdadder's thing", collection = root_collection, uploaded_by_user = bird_adder)
            make(; title = "birdadder's bird", collection = birds_collection, uploaded_by_user = bird_adder)
            make(; title = "birdadder's bird", collection = birds_collection, uploaded_by_user = bird_adder)
            # test_site_name_is_shown
            site = create(JuangoCMS.Site; hostname = "localhost", port = 80, site_name = "Test site", is_default_site = true,
                          root_page = Juango.add_root!(Page; title = "Root", slug = "root", live = true))
            @test occursin("Test site", ed_ss_summary(ed_ss_request(superuser), T))
            # test_user_with_permissions_is_shown_panel
            @test JuangoCMS.is_shown(T(ed_ss_request(superuser)))
            # test_user_with_no_permissions_is_not_shown_panel
            @test !JuangoCMS.is_shown(T(ed_ss_request(cms_user("cmstest-moderator"; access_admin = true))))
            # test_user_sees_proper_image_count / test_user_sees_proper_document_count
            for (u, content) in ((superuser, "3 $label"), (bird_adder, "2 $label"), (bird_chooser, "2 $label"))
                @test occursin(content, ed_ss_summary(ed_ss_request(get(objects(Juango.User); id = u.id)), T))
            end
        end
    end
end

@testset "wagtail tests.py: TestHome.test_summary_items (construct_homepage_summary_items)" begin
    cms_block() do
        c = Client(); cms_login(c)
        r = get(c, ed_ub_url("home"))
        @test r.status == 200 && occursin("<section class=\"w-summary\"", text(r))
        @test occursin(r"\d+ Pages <span class=\"w-sr-only\">", text(r))
        with_hook("construct_homepage_summary_items", (request, items) -> push!(items, "<li>0 broken links</li>")) do
            @test occursin("<li>0 broken links</li>", text(get(c, ed_ub_url("home"))))
        end
    end
end
