# Search promotions (src/search_promotions/*.jl, the "cmssearchpromotions" app), with Wagtail's own tests ported:
# wagtail/contrib/search_promotions/tests.py. Wagtail's test classes are the testsets, their test methods comments.
# Left out, each noted where it would be: exact query counts (Juango's session and user queries aren't Django's: the
# listing is checked to make the same number of queries however many promotions and hits there are) and breadcrumbs
# markup (checked in the context). Helpers are named sp_pr_ (test files share one process).
# julia --project=test lib/JuangoCMS/test/cms_search_promotions.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

const SpPrQuery = JuangoCMS.Query
const SpPrHits = JuangoCMS.QueryDailyHits
const SpPrPick = JuangoCMS.SearchPromotion
const SP_PR_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmssearchpromotions"])

# --- the migration, then the tables -----------------------------------------------------------------------------------

@testset "cmssearchpromotions migrations" begin
    override_settings(; INSTALLED_APPS = SP_PR_APPS) do
        tables = ["cmssearchpromotions_query", "cmssearchpromotions_querydailyhits", "cmssearchpromotions_searchpromotion"]
        redirect_stdout(devnull) do
            call_command("migrate", "cmssearchpromotions")
        end
        @test all(t -> Juango.table_exists(Juango.backend(), t), tables)
        redirect_stdout(devnull) do
            call_command("migrate", "cmssearchpromotions", "zero")
        end
        @test !any(t -> Juango.table_exists(Juango.backend(), t), tables)
        redirect_stdout(devnull) do
            call_command("migrate", "cmssearchpromotions")      # (the real tables)
        end
        Juango.update_permissions!(Any[SpPrQuery, SpPrHits, SpPrPick])     # (the app's models count while it's installed)
    end
end
append!(PORT_MODELS, Any[SpPrQuery, SpPrHits, SpPrPick])

# --- helpers ------------------------------------------------------------------------------------------------------------

"Wagtail's TestCase with the test fixture: the cms app and the search promotions app installed."
function sp_pr_block(f; kw...)
    cms_block(; kw...) do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssearchpromotions"])) do
            f()
        end
    end
end
"Wagtail's `self.login()`: a client with a superuser."
sp_pr_login() = (c = Client(); u = cms_login(c); (c, u))
sp_pr_url(name; kw...) = reverse_url("cmsadmin:searchpromotions_" * name; kw...)
sp_pr_get(name) = JuangoCMS.get_promotion_query(name)
sp_pr_picks(q) = collect(filter(objects(SpPrPick); query_id = q.id))
sp_pr_pick!(q; kw...) = create(SpPrPick; query_id = q.id, kw...)
"Wagtail's `_add_N_hits`: `n` hits on the day (at least 2)."
function sp_pr_add_hits!(q, n; date = Dates.today())
    n < 2 && throw(ArgumentError("You must add at least 2 hits"))
    JuangoCMS.add_query_hit!(q; date = date)
    update!(filter(objects(SpPrHits); query_id = q.id, date = date); hits = F(:hits) + n - 1)
end
"No longer a superuser, with the editor's access and these permissions (codenames)."
function sp_pr_demote!(u, perms)
    u.is_superuser = false
    save!(u)
    foreach(p -> Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = p)), vcat(["access_admin"], perms))
    u
end
sp_pr_redirects(r, url) = r.status == 302 && Juango.getheader(r, "Location") == url
"A formset's errors as Wagtail's assertFormSetError reads them: the formset's own (`i = nothing`), a form's non-field errors or a field's."
sp_pr_fs_errors(fs, i, field) = i === nothing ? collect(String, Juango.non_form_errors(fs)) :
    field === nothing ? collect(String, Juango.non_field_errors(fs.forms[i+1])) : get(fs.forms[i+1].errors, Symbol(field), String[])
"A formset's POST data: the management form and each row's values (`editors_picks-<i>-<key>`)."
function sp_pr_post(query_string, rows; initial = 0)
    d = Dict{String,Any}("query_string" => query_string, "editors_picks-TOTAL_FORMS" => string(length(rows)),
                         "editors_picks-INITIAL_FORMS" => string(initial), "editors_picks-MAX_NUM_FORMS" => "1000")
    for (i, row) in enumerate(rows), (k, v) in row
        d["editors_picks-$(i - 1)-$k"] = string(v)
    end
    d
end
sp_pr_logs(p) = collect(JuangoCMS.get_logs_for_instance(p))

# --- TestSearchPromotions -----------------------------------------------------------------------------------------------

@testset "TestSearchPromotions" begin
    sp_pr_block() do
        # test_search_pick_create
        sp_pr_pick!(sp_pr_get("root page"); page_id = 1, sort_order = 0, description = "First search promotion")
        @test length(sp_pr_picks(sp_pr_get("root page"))) == 1
        @test first(sp_pr_picks(sp_pr_get("root page"))).page_id == 1
        delete!(objects(SpPrPick))
        # test_search_pick_link_create
        sp_pr_pick!(sp_pr_get("root page"); external_link_url = "https://wagtail.org", sort_order = 0, description = "First search promotion")
        @test length(sp_pr_picks(sp_pr_get("root page"))) == 1
        @test first(sp_pr_picks(sp_pr_get("root page"))).external_link_url == "https://wagtail.org"
        delete!(objects(SpPrPick))
        # test_search_pick_ordering
        sp_pr_pick!(sp_pr_get("root page"); page_id = 1, sort_order = 0, description = "First search pick")
        sp_pr_pick!(sp_pr_get("root page"); page_id = 1, sort_order = 2, description = "Last search pick")
        sp_pr_pick!(sp_pr_get("root page"); external_link_url = "https://wagtail.org", sort_order = 1, description = "Middle search pick")
        picks = sp_pr_picks(sp_pr_get("root page"))
        @test length(picks) == 3
        @test first(picks).description == "First search pick"
        @test last(picks).description == "Last search pick"
        delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_get_most_popular
        sp_pr_add_hits!(sp_pr_get("popular"), 5)
        sp_pr_pick!(sp_pr_get("popular"); page_id = 2, sort_order = 0, description = "Popular search pick")
        sp_pr_pick!(sp_pr_get("uninteresting"); page_id = 1, sort_order = 2, description = "Uninteresting search pick")
        @test count(JuangoCMS.most_popular_queries()) == 1
        pp = first(sp_pr_picks(sp_pr_get("popular")))
        @test pp.description == "Popular search pick"
        @test JuangoCMS.query_hits(pp.query) == 5
        delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_get_most_popular_since
        today = Dates.today()
        sp_pr_add_hits!(sp_pr_get("popular"), 5; date = today - Day(5))
        surprise = sp_pr_get("surprise")
        for d in (today, today - Day(2), today - Day(5))
            JuangoCMS.add_query_hit!(surprise; date = d)
        end
        sp_pr_pick!(sp_pr_get("popular"); page_id = 2, sort_order = 0, description = "Popular search pick")
        sp_pr_pick!(sp_pr_get("surprise"); page_id = 2, sort_order = 2, description = "Surprising search pick")
        @test count(JuangoCMS.most_popular_queries(; date_since = today - Day(2))) == 1
        sp = first(sp_pr_picks(sp_pr_get("surprise")))
        @test sp.description == "Surprising search pick"
        @test JuangoCMS.query_hits(sp.query) == 3
        # (JuangoCMS: the hits since the date, as Wagtail's annotation over the filtered join)
        @test first(JuangoCMS.most_popular_queries(; date_since = today - Day(2)))._hits == 2
        # (Wagtail's __str__ and __repr__)
        @test string(sp) == "surprise - $(get(objects(Page); id = 2).title)"
        @test JuangoCMS.search_promotion_repr(sp) == "SearchPromotion(query=\"surprise\", page=\"$(get(objects(Page); id = 2).title)\")"
        link = sp_pr_pick!(sp_pr_get("surprise"); external_link_url = "https://wagtail.org", external_link_text = "Wagtail")
        @test JuangoCMS.search_promotion_repr(link) == "SearchPromotion(query=\"surprise\", external link=\"Wagtail\")"
        @test JuangoCMS.search_promotion_link(link) == "https://wagtail.org"
        @test JuangoCMS.search_promotion_link(sp).id == 2
    end
end

@testset "TestGetSearchPromotionsTemplateTag" begin
    sp_pr_block() do
        # test_get_search_promotions_template_tag
        pick = sp_pr_pick!(sp_pr_get("root page"); page_id = 1, sort_order = 0, description = "First search pick")
        sp_pr_pick!(sp_pr_get("root page again"); page_id = 1, sort_order = 0, description = "Second search pick")
        @test [p.id for p in JuangoCMS.get_search_promotions("root page")] == [pick.id]
        # test_get_search_promotions_with_none_query_string
        @test collect(JuangoCMS.get_search_promotions(nothing)) == Any[]
        # (the tag in a template)
        t = Juango.Template("{% load cms_search_promotions_tags %}{% get_search_promotions q as picks %}{% for p in picks %}[{{ p.description }}|{{ p.title }}]{% endfor %}")
        @test Juango.render(t, Dict("q" => "Root  Page")) == "[First search pick|$(get(objects(Page); id = 1).title)]"
    end
end

# --- TestSearchPromotionsIndexView ---------------------------------------------------------------------------------------

@testset "TestSearchPromotionsIndexView" begin
    sp_pr_block() do
        c, user = sp_pr_login()
        idx = sp_pr_url("index")
        # test_simple
        r = get(c, idx)
        @test r.status == 200
        @test "cms/admin/search_promotions/index.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Promoted search results")]
        # (JuangoCMS: the Settings menu's item)
        @test occursin("href=\"$idx\"", text(r))
        # test_search
        r = get(c, idx; data = Dict("q" => "Hello"))
        @test r.status == 200
        @test r.context["query_string"] == "Hello"
        @test occursin("Sorry, no promoted results match \"<em>Hello</em>\"", text(r))
        # test_search_with_results
        sp_pr_pick!(sp_pr_get("search promotion query"); page_id = 1)
        sp_pr_pick!(sp_pr_get("search promotion query"); external_link_url = "https://wagtail.org")
        r = get(c, idx; data = Dict("q" => "search promotion query"))
        @test r.status == 200
        @test r.context["query_string"] == "search promotion query"
        @test occursin("<a href=\"/admin/pages/1/edit/\" class=\"nolink\">", text(r))
        @test occursin("<a href=\"https://wagtail.org\" class=\"nolink\" target=\"_blank\" rel=\"noreferrer\">", text(r))
        # (the results alone, which the search reloads)
        r = get(c, sp_pr_url("index_results"); data = Dict("q" => "search promotion query"))
        @test "cms/admin/search_promotions/index_results.html" in r.templates && !("cms/admin/search_promotions/index.html" in r.templates)
        delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # (make_search_picks)
        for i in 0:49
            sp_pr_pick!(sp_pr_get("query $i"); page_id = 1, sort_order = 0, description = "First search pick")
        end
        # test_pagination
        r = get(c, idx; data = Dict("p" => "2"))
        @test r.status == 200 && "cms/admin/search_promotions/index.html" in r.templates
        @test r.context["page_obj"].number == 2
        # test_pagination_invalid
        r = get(c, idx; data = Dict("p" => "Hello World!"))
        @test r.status == 200 && r.context["page_obj"].number == 1
        # test_pagination_out_of_range
        r = get(c, idx; data = Dict("p" => "99999"))
        @test r.status == 200 && r.context["page_obj"].number == r.context["paginator"].num_pages
        # test_num_queries (Juango's queries aren't Django's 11: the same number with more promotions and hits)
        get(c, idx)
        _, n1 = Juango.count_queries(() -> get(c, idx))
        for i in 0:19
            q = sp_pr_get("query $i")
            for j in 0:4
                sp_pr_pick!(q; page_id = j % 2 + 1, sort_order = j, description = "Search pick $j")
                create(SpPrHits; query_id = q.id, date = Dates.today() - Day(j), hits = j)
            end
        end
        _, n2 = Juango.count_queries(() -> get(c, idx))
        @test n1 == n2
        # test_results_are_ordered_alphabetically
        sp_pr_pick!(sp_pr_get("aaargh snake"); page_id = 1, sort_order = 0, description = "ooh, it's a snake")
        sp_pr_pick!(sp_pr_get("beloved snake"); page_id = 1, sort_order = 0, description = "beloved snake goes ssSSSS")
        r = get(c, idx)
        @test r.status == 200
        @test r.context["queries"][1].query_string == "aaargh snake"
        @test r.context["queries"][2].query_string == "beloved snake"
        delete!(objects(SpPrHits)); delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_multiple_searchpromotions
        for i in 0:9
            JuangoCMS.add_query_hit!(sp_pr_get("root page"); date = Dates.today() - Day(i))
        end
        sp_pr_pick!(sp_pr_get("root page"); page_id = 1, sort_order = 0, description = "First search pick")
        sp_pr_pick!(sp_pr_get("root page"); page_id = 2, sort_order = 0, description = "Second search pick")
        r = get(c, idx)
        @test occursin("<td>10</td>", text(r))
        @test JuangoCMS.query_hits(sp_pr_get("root page")) == 10
        @test occursin("<a href=\"$(reverse_url("cmsadmin:edit"; page_id = 1))\"", text(r))
        @test occursin("<a href=\"$(reverse_url("cmsadmin:edit"; page_id = 2))\"", text(r))
        @test length(sp_pr_picks(sp_pr_get("root page"))) == 2
        delete!(objects(SpPrHits)); delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_results_ordering
        for i in 0:49
            sp_pr_pick!(sp_pr_get("query $i"); page_id = 1, sort_order = 0, description = "First search pick")
        end
        sp_pr_pick!(sp_pr_get("zyzzyvas"); page_id = 1, sort_order = 0, description = "no definition found, this is a valid scrabble word though")
        sp_pr_pick!(sp_pr_get("aardwolf"); page_id = 1, sort_order = 22, description = "Striped hyena of southeast Africa that feeds chiefly on insects")
        q = sp_pr_get("optimal"); sp_pr_add_hits!(q, 50); sp_pr_pick!(q; page_id = 1, sort_order = 15, description = "An oddly popular search term?")
        q = sp_pr_get("suboptimal"); sp_pr_add_hits!(q, 25); sp_pr_pick!(q; page_id = 1, sort_order = 15, description = "Not as popular")
        objs(r) = collect(r.context["page_obj"].object_list)
        r = get(c, idx * "?ordering=-query_string")
        @test r.status == 200 && objs(r)[1].query_string == "zyzzyvas"
        r = get(c, idx * "?ordering=-query_string&p=3")
        @test r.status == 200 && objs(r)[end].query_string == "aardwolf"
        r = get(c, idx * "?ordering=query_string")
        @test r.status == 200 && objs(r)[1].query_string == "aardwolf"
        r = get(c, idx * "?ordering=-views")
        @test r.status == 200 && objs(r)[1].query_string == "optimal" && objs(r)[2].query_string == "suboptimal"
        r = get(c, idx * "?ordering=views&p=3")
        @test r.status == 200 && objs(r)[end].query_string == "optimal" && objs(r)[end-1].query_string == "suboptimal"
        # test_get_with_no_permission
        sp_pr_demote!(user, String[])
        @test sp_pr_redirects(get(c, idx), reverse_url("cmsadmin:home"))
        # (nor the menu item)
        @test !occursin("href=\"$idx\"", text(get(c, reverse_url("cmsadmin:home"))))
        # test_get_with_edit_permission_only
        sp_pr_demote!(reload_user(user), ["change_searchpromotion"])
        r = get(c, idx)
        @test r.status == 200 && "cms/admin/search_promotions/index.html" in r.templates
        @test !occursin("href=\"$(sp_pr_url("add"))\"", text(r))
    end
end

# --- TestSearchPromotionsAddView -----------------------------------------------------------------------------------------

@testset "TestSearchPromotionsAddView" begin
    sp_pr_block() do
        c, user = sp_pr_login()
        add, idx = sp_pr_url("add"), sp_pr_url("index")
        # test_simple
        r = get(c, add)
        @test r.status == 200 && "cms/admin/search_promotions/add.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => idx, "title" => "Promoted search results"),
                                              Dict("url" => "", "title" => "New: Promoted search result")]
        @test occursin("name=\"editors_picks-TOTAL_FORMS\"", text(r))
        @test occursin("Choose from popular search terms", text(r))
        # (JuangoCMS: the recommendations are an InlinePanel, which the admin's script drives, with an empty form to add;
        # the popular terms a modal chooser filling the term's field)
        html = text(r)
        @test occursin(r"<fieldset [^>]*id=\"promoted-search-results\"[^>]*data-inline-panel data-formset-prefix=\"editors_picks\"", html)
        @test occursin("class=\"inline-panel-children\"", html) && occursin("inline-panel-add-button", html)
        t = match(r"<template id=\"id_editors_picks-EMPTY_FORM_TEMPLATE\">(.*?)</template>"s, html).captures[1]
        @test occursin("id=\"inline_child_editors_picks-__prefix__\"", t) && occursin("name=\"editors_picks-__prefix__-ORDER\"", t)
        @test occursin("data-inline-panel-child-delete", t) && occursin("data-inline-panel-child-move-up", t)
        @test occursin(r"data-query-chooser data-chooser-url=\"/admin/searchpicks/queries/chooser/\" data-chooser-target=\"id_query_string\"", html)
        @test occursin("[data-query-chooser]", html) && !occursin("window.open(chooser", html)
        # test_post
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "page" => 1, "description" => "Hello")]))
        @test sp_pr_redirects(r, idx)
        @test exists(filter(objects(SpPrPick); query_id = sp_pr_get("test").id, page_id = 1))
        picks = sp_pr_picks(sp_pr_get("test"))
        @test length(picks) == 1 && picks[1].page_id == 1
        logs = sp_pr_logs(picks[1])
        @test length(logs) == 1 && logs[1].action == "wagtail.create"
        delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_with_multiple_picks
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "page" => 1, "description" => "Hello"),
                                                    Dict("DELETE" => "", "ORDER" => 1, "page" => "", "external_link_url" => "https://wagtail.org",
                                                         "external_link_text" => "Wagtail", "description" => "The landing page")]))
        @test sp_pr_redirects(r, idx)
        picks = collect(order_by(filter(objects(SpPrPick); query_id = sp_pr_get("test").id), "description"))
        @test length(picks) == 2
        @test picks[1].page_id == 1 && picks[1].description == "Hello"
        @test picks[2].external_link_url == "https://wagtail.org" && picks[2].description == "The landing page"
        for p in picks
            logs = sp_pr_logs(p)
            @test length(logs) == 1 && logs[1].action == "wagtail.create" && logs[1].user_id == user.id
        end
        # (in their order)
        @test [p.sort_order for p in order_by(filter(objects(SpPrPick); query_id = sp_pr_get("test").id), "description")] == [0, 1]
        delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_post_with_existing_query_string
        q = sp_pr_get("test")
        p1 = sp_pr_pick!(q; page_id = 1, sort_order = 0, description = "Root page")
        p2 = sp_pr_pick!(q; page_id = 2, sort_order = 1, description = "Homepage")
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 1, "external_link_url" => "https://wagtail.org",
                                                         "external_link_text" => "Wagtail", "description" => "A Django-based CMS")]))
        @test sp_pr_redirects(r, idx)
        @test Set(Tuple(x) for x in values_list(filter(objects(SpPrPick); query_id = sp_pr_get("test").id), :page_id, :external_link_url)) ==
              Set([(1, ""), (2, ""), (nothing, "https://wagtail.org")])
        delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_post_with_invalid_query_string
        r = post(c, add; data = sp_pr_post("", [Dict("DELETE" => "", "ORDER" => 0, "page" => 1, "description" => "Hello")]))
        @test r.status == 200
        @test get(r.context["form"].errors, :query_string, String[]) == ["This field is required."]
        fs = r.context["searchpicks_formset"]
        @test length(fs.forms) == 1
        @test fs.forms[1].cleaned_data[:page].id == 1
        @test fs.forms[1].cleaned_data[:description] == "Hello"
        @test isempty(sp_pr_fs_errors(fs, 0, "page")) && isempty(sp_pr_fs_errors(fs, 0, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        # test_post_with_invalid_page
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "page" => 9999999999, "description" => "Hello")]))
        @test r.status == 200
        fs = r.context["searchpicks_formset"]
        @test sp_pr_fs_errors(fs, 0, "page") == ["Select a valid choice. That choice is not one of the available choices."]
        @test isempty(sp_pr_fs_errors(fs, 0, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        # test_post_with_external_link
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "external_link_url" => "https://wagtail.org",
                                                         "external_link_text" => "Wagtail", "description" => "Hello")]))
        @test sp_pr_redirects(r, idx)
        @test exists(filter(objects(SpPrPick); query_id = sp_pr_get("test").id, external_link_url = "https://wagtail.org"))
        delete!(objects(SpPrPick)); delete!(objects(SpPrQuery))
        # test_post_without_recommendations
        r = post(c, add; data = sp_pr_post("test", Dict{String,Any}[]))
        @test r.status == 200
        @test sp_pr_fs_errors(r.context["searchpicks_formset"], nothing, nothing) == ["Please specify at least one recommendation for this search term."]
        # (the message says so, as Wagtail's produced_error_message)
        @test occursin("Please specify at least one recommendation for this search term.", text(r))
        # test_post_with_page_and_external_link
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "page" => 1, "external_link_url" => "https://wagtail.org",
                                                         "external_link_text" => "Wagtail", "description" => "Hello")]))
        @test r.status == 200
        fs = r.context["searchpicks_formset"]
        @test sp_pr_fs_errors(fs, 0, nothing) == ["Please only select a page OR enter an external link."]
        @test isempty(sp_pr_fs_errors(fs, nothing, nothing))
        # test_post_missing_recommendation
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "description" => "Hello")]))
        @test r.status == 200
        fs = r.context["searchpicks_formset"]
        @test sp_pr_fs_errors(fs, 0, nothing) == ["You must recommend a page OR an external link."]
        @test isempty(sp_pr_fs_errors(fs, nothing, nothing))
        # test_post_invalid_external_link
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "external_link_url" => "notalink",
                                                         "external_link_text" => "Wagtail", "description" => "Hello")]))
        @test r.status == 200
        fs = r.context["searchpicks_formset"]
        @test sp_pr_fs_errors(fs, 0, "external_link_url") == ["Enter a valid URL."]
        @test isempty(sp_pr_fs_errors(fs, 0, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        # test_post_missing_external_text
        r = post(c, add; data = sp_pr_post("test", [Dict("DELETE" => "", "ORDER" => 0, "external_link_url" => "https://wagtail.org")]))
        @test r.status == 200
        fs = r.context["searchpicks_formset"]
        @test sp_pr_fs_errors(fs, 0, "external_link_text") == ["You must enter an external link text if you enter an external link URL."]
        @test isempty(sp_pr_fs_errors(fs, 0, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        @test !exists(objects(SpPrPick))
        # test_get_with_no_permission
        sp_pr_demote!(user, String[])
        @test sp_pr_redirects(get(c, add), reverse_url("cmsadmin:home"))
        # test_get_with_add_permission_only
        sp_pr_demote!(reload_user(user), ["add_searchpromotion"])
        r = get(c, add)
        @test r.status == 200 && "cms/admin/search_promotions/add.html" in r.templates
    end
end

# --- TestSearchPromotionsEditView ----------------------------------------------------------------------------------------

"Wagtail's TestSearchPromotionsEditView setUp: the query \"Hello\" with two picks (the root page, then the home page)."
function sp_pr_edit_setup()
    q = sp_pr_get("Hello")
    (q, sp_pr_pick!(q; page_id = 1, sort_order = 0, description = "Root page"), sp_pr_pick!(q; page_id = 2, sort_order = 1, description = "Homepage"))
end
"The two picks' rows: these values over the defaults (`id`, `DELETE`, `ORDER`, `page`)."
sp_pr_edit_rows(p1, p2, r1 = Dict(), r2 = Dict()) =
    [merge(Dict{String,Any}("id" => p1.id, "DELETE" => "", "ORDER" => 0, "page" => 1), r1),
     merge(Dict{String,Any}("id" => p2.id, "DELETE" => "", "ORDER" => 1, "page" => 2), r2)]
"Drop a row's key (a field left out of the POST)."
sp_pr_without(d, k) = (d = copy(d); delete!(d, k); d)

@testset "TestSearchPromotionsEditView" begin
    for (name, run) in [
        "test_simple" => (c, user, q, p1, p2) -> begin
            r = get(c, sp_pr_url("edit"; query_id = q.id))
            @test r.status == 200 && "cms/admin/search_promotions/edit.html" in r.templates
            @test JuangoCMS.get_edit_url(JuangoCMS.AdminURLFinder(user), p1) == "/admin/searchpicks/$(q.id)/"
            @test r.context["breadcrumbs"] == Any[Dict("url" => sp_pr_url("index"), "title" => "Promoted search results"),
                                                  Dict("url" => "", "title" => "hello")]
            @test occursin("value=\"hello\"", text(r))
            @test occursin("name=\"editors_picks-1-id\"", text(r))
        end,
        "test_post" => (c, user, q, p1, p2) -> begin
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", sp_pr_edit_rows(p1, p2, Dict("description" => "Description has changed"),
                                                                                                      Dict("description" => "Homepage")); initial = 2))
            @test sp_pr_redirects(r, sp_pr_url("index"))
            @test get(objects(SpPrPick); id = p1.id).description == "Description has changed"
            picks = collect(order_by(filter(objects(SpPrPick); query_id = sp_pr_get("Hello").id), "description"))
            @test length(picks) == 2
            @test picks[1].page_id == 1 && picks[1].description == "Description has changed"
            @test picks[2].page_id == 2 && picks[2].description == "Homepage"
            # (each logged once: an edit; the unchanged one too, as Wagtail's test expects of its changed_objects)
            logs = sp_pr_logs(picks[1])
            @test length(logs) == 1 && logs[1].action == "wagtail.edit" && logs[1].user_id == user.id
        end,
        "test_post_with_invalid_query_string" => (c, user, q, p1, p2) -> begin
            # (Wagtail's test posts to the add view)
            r = post(c, sp_pr_url("add"); data = sp_pr_post("", sp_pr_edit_rows(p1, p2, Dict("description" => "Description has changed"),
                                                                                Dict("description" => "Homepage")); initial = 2))
            @test r.status == 200
            @test get(r.context["form"].errors, :query_string, String[]) == ["This field is required."]
            fs = r.context["searchpicks_formset"]
            @test length(fs.forms) == 2
            @test fs.forms[1].cleaned_data[:page].id == 1
            @test fs.forms[1].cleaned_data[:description] == "Description has changed"
            @test isempty(sp_pr_fs_errors(fs, 0, "page")) && isempty(sp_pr_fs_errors(fs, 0, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        end,
        "test_post_with_invalid_page" => (c, user, q, p1, p2) -> begin
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", sp_pr_edit_rows(p1, p2, Dict(), Dict("page" => 9214599)); initial = 2))
            @test r.status == 200
            fs = r.context["searchpicks_formset"]
            @test sp_pr_fs_errors(fs, 1, "page") == ["Select a valid choice. That choice is not one of the available choices."]
            @test isempty(sp_pr_fs_errors(fs, 0, nothing)) && isempty(sp_pr_fs_errors(fs, 1, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        end,
        "test_post_change_query_string" => (c, user, q, p1, p2) -> begin
            current = Set(p.id for p in sp_pr_picks(q))
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello again", sp_pr_edit_rows(p1, p2, Dict("description" => "Description has changed"),
                                                                                                            Dict("description" => "Homepage")); initial = 2))
            @test sp_pr_redirects(r, sp_pr_url("index"))
            nq = sp_pr_get("Hello again")
            @test Set(p.id for p in sp_pr_picks(nq)) == current
            p1 = get(objects(SpPrPick); id = p1.id)
            @test p1.query_id == nq.id
            @test isempty(sp_pr_picks(q))
            @test p1.description == "Description has changed"
            # (every pick logged as edited: the term changed)
            @test all(p -> [l.action for l in sp_pr_logs(p)] == ["wagtail.edit"], sp_pr_picks(nq))
        end,
        "test_post_reorder" => (c, user, q, p1, p2) -> begin
            @test sp_pr_picks(sp_pr_get("Hello"))[1].id == p1.id && sp_pr_picks(sp_pr_get("Hello"))[2].id == p2.id
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", sp_pr_edit_rows(p1, p2, Dict("ORDER" => 1, "description" => "Root page"),
                                                                                                      Dict("ORDER" => 0, "description" => "Homepage")); initial = 2))
            @test sp_pr_redirects(r, sp_pr_url("index"))
            @test get(objects(SpPrPick); id = p1.id).sort_order == 1
            @test get(objects(SpPrPick); id = p2.id).sort_order == 0
            @test sp_pr_picks(sp_pr_get("Hello"))[1].id == p2.id && sp_pr_picks(sp_pr_get("Hello"))[2].id == p1.id
        end,
        "test_post_with_external_link" => (c, user, q, p1, p2) -> begin
            rows = [Dict{String,Any}("id" => p1.id, "DELETE" => "", "ORDER" => 1, "external_link_url" => "https://wagtail.org",
                                     "external_link_text" => "Wagtail", "description" => "Root page"),
                    Dict{String,Any}("id" => p2.id, "DELETE" => "", "ORDER" => 0, "external_link_url" => "https://djangoproject.com",
                                     "external_link_text" => "Django", "description" => "Homepage")]
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", rows; initial = 2))
            @test sp_pr_redirects(r, sp_pr_url("index"))
            @test exists(filter(objects(SpPrPick); query_id = sp_pr_get("Hello").id, external_link_url = "https://wagtail.org"))
            @test exists(filter(objects(SpPrPick); query_id = sp_pr_get("Hello").id, external_link_url = "https://djangoproject.com"))
        end,
        "test_post_delete_recommendation" => (c, user, q, p1, p2) -> begin
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", sp_pr_edit_rows(p1, p2, Dict("description" => "Root page"),
                                                                                                      Dict("DELETE" => "1", "description" => "Homepage")); initial = 2))
            @test sp_pr_redirects(r, sp_pr_url("index"))
            @test !exists(filter(objects(SpPrPick); id = p2.id))
            @test exists(filter(objects(SpPrPick); id = p1.id))
            # (logged before it went)
            @test [l.action for l in collect(filter(objects(JuangoCMS.ModelLogEntry); object_id = string(p2.id), content_type_id = get_for_model(SpPrPick).id))] == ["wagtail.delete"]
        end,
        "test_post_without_recommendations" => (c, user, q, p1, p2) -> begin
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", sp_pr_edit_rows(p1, p2, Dict("DELETE" => "1", "description" => "Root page"),
                                                                                                      Dict("DELETE" => "1", "description" => "Homepage")); initial = 2))
            @test r.status == 200
            @test sp_pr_fs_errors(r.context["searchpicks_formset"], nothing, nothing) == ["Please specify at least one recommendation for this search term."]
        end,
        "test_post_with_page_and_external_link" => (c, user, q, p1, p2) -> begin
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", sp_pr_edit_rows(p1, p2, Dict("description" => "Root page"),
                                                                                                      Dict("description" => "Homepage", "external_link_url" => "https://wagtail.org",
                                                                                                           "external_link_text" => "Wagtail")); initial = 2))
            @test r.status == 200
            fs = r.context["searchpicks_formset"]
            @test sp_pr_fs_errors(fs, 1, nothing) == ["Please only select a page OR enter an external link."]
            @test isempty(sp_pr_fs_errors(fs, nothing, nothing)) && isempty(sp_pr_fs_errors(fs, 0, nothing))
        end,
        "test_post_missing_recommendation" => (c, user, q, p1, p2) -> begin
            rows = sp_pr_edit_rows(p1, p2, Dict("description" => "Root page"), Dict("description" => "Homepage", "external_link_url" => "https://wagtail.org",
                                                                                    "external_link_text" => "Wagtail"))
            rows = [sp_pr_without(rows[1], "page"), sp_pr_without(rows[2], "page")]
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", rows; initial = 2))
            @test r.status == 200
            fs = r.context["searchpicks_formset"]
            @test sp_pr_fs_errors(fs, 0, nothing) == ["You must recommend a page OR an external link."]
            @test isempty(sp_pr_fs_errors(fs, nothing, nothing)) && isempty(sp_pr_fs_errors(fs, 1, nothing))
        end,
        "test_post_invalid_external_link" => (c, user, q, p1, p2) -> begin
            rows = sp_pr_edit_rows(p1, p2, Dict("description" => "Root page"), Dict("description" => "Homepage", "external_link_url" => "notalink",
                                                                                    "external_link_text" => "Wagtail"))
            rows[2] = sp_pr_without(rows[2], "page")
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", rows; initial = 2))
            @test r.status == 200
            fs = r.context["searchpicks_formset"]
            @test sp_pr_fs_errors(fs, 1, "external_link_url") == ["Enter a valid URL."]
            @test isempty(sp_pr_fs_errors(fs, 1, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        end,
        "test_post_missing_external_text" => (c, user, q, p1, p2) -> begin
            rows = sp_pr_edit_rows(p1, p2, Dict("description" => "Root page"), Dict("description" => "Homepage", "external_link_url" => "https://wagtail.org"))
            rows[2] = sp_pr_without(rows[2], "page")
            r = post(c, sp_pr_url("edit"; query_id = q.id); data = sp_pr_post("Hello", rows; initial = 2))
            @test r.status == 200
            fs = r.context["searchpicks_formset"]
            @test sp_pr_fs_errors(fs, 1, "external_link_text") == ["You must enter an external link text if you enter an external link URL."]
            @test isempty(sp_pr_fs_errors(fs, 1, nothing)) && isempty(sp_pr_fs_errors(fs, nothing, nothing))
        end,
        "test_get_with_no_permission" => (c, user, q, p1, p2) -> begin
            sp_pr_demote!(user, String[])
            @test sp_pr_redirects(get(c, sp_pr_url("edit"; query_id = q.id)), reverse_url("cmsadmin:home"))
        end,
        "test_get_with_edit_permission_only" => (c, user, q, p1, p2) -> begin
            sp_pr_demote!(user, ["change_searchpromotion"])
            r = get(c, sp_pr_url("edit"; query_id = q.id))
            @test r.status == 200 && "cms/admin/search_promotions/edit.html" in r.templates
            # (no delete button without the delete permission)
            @test !occursin(sp_pr_url("delete"; query_id = q.id), text(r))
        end]
        @testset "$name" begin
            sp_pr_block() do
                c, user = sp_pr_login()
                run(c, user, sp_pr_edit_setup()...)
            end
        end
    end
end

# --- TestSearchPromotionsDeleteView --------------------------------------------------------------------------------------

@testset "TestSearchPromotionsDeleteView" begin
    sp_pr_block() do
        c, user = sp_pr_login()
        q = sp_pr_get("Hello")
        p1 = sp_pr_pick!(q; page_id = 1, description = "Root page")
        p2 = sp_pr_pick!(q; page_id = 2, description = "Homepage")
        del = sp_pr_url("delete"; query_id = q.id)
        # test_simple
        r = get(c, del)
        @test r.status == 200 && "cms/admin/search_promotions/confirm_delete.html" in r.templates
        # test_get_with_edit_permission_only (before the post deletes them)
        u2 = cms_user("cmstest-editor"; access_admin = true)
        Juango.add!(u2.user_permissions, get(objects(Juango.Permission); codename = "delete_searchpromotion"))
        c2 = Client(); force_login!(c2, u2)
        r = get(c2, del)
        @test r.status == 200 && "cms/admin/search_promotions/confirm_delete.html" in r.templates
        # test_get_with_no_permission
        u3 = cms_user("cmstest-other"; access_admin = true)
        c3 = Client(); force_login!(c3, u3)
        @test sp_pr_redirects(get(c3, del), reverse_url("cmsadmin:home"))
        # test_post
        r = post(c, del)
        @test sp_pr_redirects(r, sp_pr_url("index"))
        @test !exists(filter(objects(SpPrPick); id = p2.id))
        @test !exists(filter(objects(SpPrPick); id = p1.id))
        # (each logged as deleted)
        @test count(filter(objects(JuangoCMS.ModelLogEntry); action = "wagtail.delete", content_type_id = get_for_model(SpPrPick).id)) == 2
    end
end

# --- TestGarbageCollectManagementCommand, TestQueryChooserView ------------------------------------------------------------

@testset "TestGarbageCollectManagementCommand" begin
    sp_pr_block() do
        # test_garbage_collect_command
        old, recent = Dates.today() - Day(14), Dates.today() - Day(1)
        to_delete, recent_ids, promoted = Int[], Int[], Int[]
        for i in 0:9
            q = sp_pr_get("Hello $i"); JuangoCMS.add_query_hit!(q; date = old); push!(to_delete, q.id)
        end
        for i in 0:9
            q = sp_pr_get("World $i"); JuangoCMS.add_query_hit!(q; date = recent); push!(recent_ids, q.id)
        end
        for i in 0:9
            q = sp_pr_get("Foo bar $i"); JuangoCMS.add_query_hit!(q; date = old)
            sp_pr_pick!(q; page_id = 1, sort_order = 0, description = "Test"); push!(promoted, q.id)
        end
        redirect_stdout(devnull) do
            call_command("searchpromotions_garbage_collect")
        end
        @test !exists(filter(objects(SpPrQuery); id__in = to_delete))
        @test !exists(filter(objects(SpPrHits); date = old, query_id__in = to_delete))
        @test count(filter(objects(SpPrQuery); id__in = recent_ids)) == 10
        @test count(filter(objects(SpPrHits); date = recent, query_id__in = recent_ids)) == 10
        @test count(filter(objects(SpPrQuery); id__in = promoted)) == 10
        @test count(filter(objects(SpPrHits); date = recent, query_id__in = promoted)) == 0
    end
end

@testset "TestQueryChooserView" begin
    sp_pr_block() do
        c, _ = sp_pr_login()
        url = "/admin/searchpicks/queries/chooser/"
        # test_simple
        r = get(c, url)
        @test r.status == 200
        @test "cms/admin/search_promotions/queries/chooser/chooser.html" in r.templates
        @test Juango.JSON.parse(text(r))["step"] == "chooser"
        # test_search
        @test get(c, url; data = Dict("q" => "Hello")).status == 200
        # test_pagination
        @test get(c, url; data = Dict("p" => "1")).status == 200
        @test get(c, url; data = Dict("p" => "9999")).status == 404
        # (JuangoCMS: the popular terms, the most first, and the results alone)
        sp_pr_add_hits!(sp_pr_get("less popular"), 2)
        sp_pr_add_hits!(sp_pr_get("popular"), 5)
        r = get(c, sp_pr_url("chooserresults"))
        @test "cms/admin/search_promotions/queries/chooser/results.html" in r.templates
        @test [q["query_string"] for q in r.context["queries"]] == ["popular", "less popular"]
        @test occursin("data-querystring=\"popular\"", text(r))
        # (the modal's step has the terms to choose: a.choose-query, which the admin's script answers with the term)
        @test occursin("class=\"choose-query\"", Juango.JSON.parse(text(get(c, url)))["html"])
        r = get(c, sp_pr_url("chooserresults"); data = Dict("q" => "LESS"))
        @test [q["query_string"] for q in r.context["queries"]] == ["less popular"]
    end
end

# --- TestHitCounter, TestQueryStringNormalisation, TestQueryPopularity --------------------------------------------------

@testset "TestHitCounter" begin
    sp_pr_block() do
        # test_no_hits
        @test JuangoCMS.query_hits(sp_pr_get("Hello")) == 0
        # test_hit
        JuangoCMS.add_query_hit!(sp_pr_get("Hello"))
        @test JuangoCMS.query_hits(sp_pr_get("Hello")) == 1
        # test_10_hits
        for _ in 1:9
            JuangoCMS.add_query_hit!(sp_pr_get("Hello"))
        end
        @test JuangoCMS.query_hits(sp_pr_get("Hello")) == 10
    end
end

@testset "TestQueryStringNormalisation" begin
    sp_pr_block() do
        q = sp_pr_get("  Hello  World!  ")
        # test_normalisation
        @test string(q) == "hello world!"
        # test_equivalent_queries
        for s in ["  Hello World!", "Hello World!  ", "hello  world!", "  Hello  world!  "]
            @test sp_pr_get(s).id == q.id
        end
        # test_different_queries
        for s in ["HelloWorld", "HelloWorld!", "  Hello  World  ", "Hello"]
            @test sp_pr_get(s).id != q.id
        end
        # (normalised when saved, too)
        @test create(SpPrQuery; query_string = "  MIXED   Case ").query_string == "mixed case"
    end
end

@testset "TestQueryPopularity" begin
    sp_pr_block() do
        # test_query_popularity
        sp_pr_add_hits!(sp_pr_get("unpopular query"), 3)
        sp_pr_add_hits!(sp_pr_get("popular query"), 10)
        ids() = [q.id for q in JuangoCMS.most_popular_queries()]
        @test length(ids()) == 2
        @test ids() == [sp_pr_get("popular query").id, sp_pr_get("unpopular query").id]
        sp_pr_add_hits!(sp_pr_get("little popular query"), 5)
        @test ids() == [sp_pr_get("popular query").id, sp_pr_get("little popular query").id, sp_pr_get("unpopular query").id]
        sp_pr_add_hits!(sp_pr_get("unpopular query"), 20)
        @test ids() == [sp_pr_get("unpopular query").id, sp_pr_get("popular query").id, sp_pr_get("little popular query").id]
    end
end

# --- TestQueryHitsReportView, TestFilteredQueryHitsView ---------------------------------------------------------------

"The report's rows as its page shows them: each row's cells' text."
sp_pr_report_rows(r) = [[string(x["query_string"]), string(x["hits"])] for x in r.context["rows"]]

@testset "TestQueryHitsReportView" begin
    sp_pr_block() do
        c, user = sp_pr_login()
        url = sp_pr_url("search_terms")
        q3 = sp_pr_get("A query with three hits"); sp_pr_add_hits!(q3, 3)
        sp_pr_get("a query with no hits")
        JuangoCMS.add_query_hit!(sp_pr_get("A query with one hit"))
        sp_pr_add_hits!(sp_pr_get("A query with two hits"), 2)
        # test_simple
        r = get(c, url)
        @test r.status == 200
        @test "cms/admin/search_promotions/search_terms.html" in r.templates && "cms/admin/search_promotions/search_terms_results.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Search terms")]
        @test sp_pr_report_rows(r) == [["a query with three hits", "3"], ["a query with two hits", "2"], ["a query with one hit", "1"]]
        @test occursin(r"<th[^>]*><a [^>]*>Search term\(s\)</a></th><th[^>]*><a [^>]*>Views</a></th>", text(r))
        @test occursin("<td>a query with three hits</td><td>3</td>", text(r))
        @test !occursin("There are no results.", text(r))
        @test !occursin("w-active-filters", text(r))
        @test occursin("<title>Search terms - JuangoCMS</title>", text(r))
        # (the Reports menu's item, for superusers)
        @test occursin("href=\"$url\"", text(get(c, reverse_url("cmsadmin:home"))))
        # test_csv_export
        r = post(c, url * "?export=csv")
        @test r.status == 200
        @test split(String(copy(r.body)), "\r\n"; keepempty = false) ==
              ["Search term(s),Views", "a query with three hits,3", "a query with two hits,2", "a query with one hit,1"]
        # test_xlsx_export
        r = post(c, url * "?export=xlsx")
        @test r.status == 200
        cells = Juango.read_xlsx(Vector{UInt8}(r.body))
        @test [[string(v) for v in row] for row in cells] ==
              [["Search term(s)", "Views"], ["a query with three hits", "3"], ["a query with two hits", "2"], ["a query with one hit", "1"]]
        # test_ordering
        for (ordering, results) in [
                "query_string" => [["a query with one hit", "1"], ["a query with three hits", "3"], ["a query with two hits", "2"]],
                "-query_string" => [["a query with two hits", "2"], ["a query with three hits", "3"], ["a query with one hit", "1"]],
                "_hits" => [["a query with one hit", "1"], ["a query with two hits", "2"], ["a query with three hits", "3"]],
                "-_hits" => [["a query with three hits", "3"], ["a query with two hits", "2"], ["a query with one hit", "1"]]]
            r = get(c, url; data = Dict("ordering" => ordering))
            @test r.status == 200
            @test sp_pr_report_rows(r) == results
        end
        # test_hits_column_localized
        sp_pr_add_hits!(q3, 10_000)
        r = get(c, url; headers = Dict("Accept-Language" => "en"))
        @test occursin("<td>a query with three hits</td><td>10,003</td>", text(r))
        # test_get_with_no_permissions
        sp_pr_demote!(user, String[])
        @test sp_pr_redirects(get(c, url), reverse_url("cmsadmin:home"))
        @test !occursin("href=\"$url\"", text(get(c, reverse_url("cmsadmin:home"))))
    end
end

@testset "TestFilteredQueryHitsView" begin
    sp_pr_block() do
        c, _ = sp_pr_login()
        url = sp_pr_url("search_terms")
        today = Dates.Date(Juango.localtime(Juango.timezone_now()))
        JuangoCMS.add_query_hit!(sp_pr_get("This will be found"); date = today)
        # test_search_by_query_string
        r = get(c, url; data = Dict("q" => "Found"))
        @test r.status == 200
        @test occursin("this will be found", text(r)) && !occursin("There are no results.", text(r))
        @test !occursin("w-active-filters", text(r))
        r = get(c, url; data = Dict("q" => "Not found"))
        @test r.status == 200
        @test occursin("There are no results.", text(r)) && !occursin("this will be found", text(r))
        # test_filter_by_date
        from = Date(Dates.year(today), 1, 1)
        r = get(c, url; data = Dict("hit_date_from" => string(from)))
        @test r.status == 200
        @test occursin("this will be found", text(r)) && !occursin("There are no results.", text(r))
        @test occursin("data-w-active-filter-id=\"id_hit_date\"", text(r)) && occursin("Date: $(from)", text(r))
        r = get(c, url; data = Dict("hit_date_from" => string(today + Year(1)), "hit_date_to" => string(today + Year(2))))
        @test r.status == 200
        @test occursin("There are no results.", text(r)) && !occursin("this will be found", text(r))
        # test_query_verbose_name_plural
        @test Juango.modelmeta(SpPrQuery).verbose_name_plural == "queries"
    end
end
