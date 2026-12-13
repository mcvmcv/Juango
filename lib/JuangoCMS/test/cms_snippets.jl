# Snippets: registering, the snippets' index, the listing, and the chooser block, widget and panel (src/admin/snippets.jl,
# viewsets.jl), with Wagtail's own tests ported: wagtail/snippets/tests/test_snippet_models.py, test_index_view.py,
# test_list_view.py, test_chooser_block.py, test_chooser_widget.py and test_chooser_panel.py. Wagtail's test classes
# are the testsets, their test methods comments. Left out, each noted where it would be: translations and locales
# (in cms_translations_snippets.jl), Wagtail's markup (Stimulus controllers, the side panels, versioned static files), log entries,
# search backends (search is `icontains` over a viewset's `search_fields`), telepath adapters (JuangoCMS's editor has
# no telepath), system checks of panels, and block deconstruction (blocks aren't in migrations).
# julia --project=test lib/JuangoCMS/test/cms_snippets.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

# --- test_snippet_models.py ------------------------------------------------------------------------------------------

@testset "TestModelOrdering" begin
    sn_block(; fixture = true) do
        delete!(objects(ST.AdvertWithTabbedInterface))
        for i in 1:9
            create(ST.AdvertWithTabbedInterface; text = "advert $i", something_else = "")
        end
        create(ST.AdvertWithTabbedInterface; text = "aaaadvert", something_else = "")
        c, _ = sn_login()
        # test_listing_respects_model_ordering
        r = get(c, sn_rev("wagtailsnippets_tests_advertwithtabbedinterface:list"))
        @test r.status == 200
        @test r.context["page_obj"].object_list[1].text == "aaaadvert"
        # test_chooser_respects_model_ordering
        r = get(c, sn_rev("wagtailsnippetchoosers_tests_advertwithtabbedinterface:choose"))
        @test r.status == 200
        @test r.context["results"].object_list[1].text == "aaaadvert"
    end
end

@testset "TestSnippetRegistering" begin
    # test_register_function
    @test ST.RegisterFunction in JuangoCMS.SNIPPET_MODELS
    # test_register_decorator (register_snippet returns the model)
    @test register_snippet isa Function && ST.RegisterDecorator in JuangoCMS.SNIPPET_MODELS
    @test_throws Juango.ImproperlyConfigured register_snippet(ST.RegisterFunction)
end

@testset "TestSnippetOrdering" begin
    # test_snippets_ordering
    @test findfirst(==(ST.AlphaSnippet), JuangoCMS.SNIPPET_MODELS) < findfirst(==(ST.ZuluSnippet), JuangoCMS.SNIPPET_MODELS)
end

# (TestSnippetEditHandlers: a snippet's base_form_class, FancySnippetForm: JuangoCMS's forms have no form classes to
# subclass. TestPanelConfigurationChecks: JuangoCMS has no system checks of panels.)

# --- test_index_view.py -------------------------------------------------------------------------------------------------

@testset "TestGetSnippetModelsForIndexView" begin
    # test_default_lists_all_snippets_without_menu_items
    @test JuangoCMS.snippet_models_for_index_view() ==
          Any[T for T in JuangoCMS.SNIPPET_MODELS if !JuangoCMS.menu_item_is_registered(snippet_viewset(T))]
    # test_setting_allows_listing_of_all_snippet_models
    override_settings(; WAGTAILSNIPPETS_MENU_SHOW_ALL = true) do
        @test JuangoCMS.snippet_models_for_index_view() == JuangoCMS.SNIPPET_MODELS
    end
end

@testset "TestSnippetIndexView" begin
    sn_block() do
        c, u = sn_login()
        idx = JuangoCMS.admin_url("wagtailsnippets:index")
        # test_simple
        r = get(c, idx)
        @test r.status == 200
        @test "cms/admin/generic/listing.html" in r.templates
        @test r.context["breadcrumbs"] == Any[Dict("url" => "", "title" => "Snippets")]
        @test !occursin("data-locale-selector", sn_html(r))
        # test_displays_snippet
        @test occursin("Adverts", sn_html(r))
        # test_get_with_limited_permissions
        u = sn_demote!(u)
        @test get(c, idx).status == 302
        # test_get_with_only_view_permissions
        Juango.add!(u.user_permissions, sn_perm(CT.Advert, "view_advert"))
        r = get(c, idx)
        @test r.status == 200
        @test "cms/admin/generic/listing.html" in r.templates
        @test occursin("<td class=\"title\"><a href=\"$(sn_rev("wagtailsnippets_tests_advert:list"))\">Adverts</a></td>", sn_html(r))
        # test_snippets_menu_item_shown_with_only_view_permission
        req = cms_request("/")
        req.user = reload_user(u)
        items = [it for it in JuangoCMS.admin_menu_items(req) if it["name"] == "snippets"]
        @test length(items) == 1
        @test items[1]["label"] == "Snippets" && items[1]["icon_name"] == "snippet" && items[1]["url"] == idx
    end
end

# --- test_list_view.py ------------------------------------------------------------------------------------------------

"A dummy button in every row's More menu (Wagtail's testapp construct_snippet_listing_buttons hook)."
function sn_dummy_button_hook(buttons, snippet, user)
    push!(buttons, JuangoCMS.Button("Dummy Button", "/dummy-button"; priority = 10))
    nothing
end
JuangoCMS.register_hook!(sn_dummy_button_hook, "construct_snippet_listing_buttons")

@testset "TestSnippetListView" begin
    sn_block() do
        c, u = sn_login()
        list = sn_rev("wagtailsnippets_tests_advert:list")
        # test_simple
        r = get(c, list)
        @test r.status == 200
        @test "cms/admin/snippets/index.html" in r.templates
        @test r.context["header_icon"] == "snippet"
        # test_ordering
        for i in 1:10
            create(CT.Advert; id = i, text = "advert $i")
        end
        r = get(c, list)
        @test r.status == 200
        @test r.context["page_obj"].object_list[1].text == "advert 10"
        delete!(objects(CT.Advert))
        # test_simple_pagination
        for p in ["0", "1", "-1", "9999", "Not a page"]
            r = get(c, list; data = Dict("p" => p))
            @test r.status == 200 && "cms/admin/snippets/index.html" in r.templates
        end
        # test_displays_add_button
        @test occursin("Add advert", sn_html(get(c, list)))
        # test_not_searchable
        @test get(c, list).context["search_form"] === nothing
        # test_register_snippet_listing_buttons_hook
        advert = create(CT.Advert; text = "My Lovely advert")
        function listing_buttons(snippet, user, next_url = nothing)
            @test snippet == advert && user.id == u.id && next_url == list
            Any[ListingButton("A useless top-level snippet listing button", "/custom-url"; priority = 10),
                JuangoCMS.Button("A useless snippet listing button inside the 'More' dropdown", "/custom-url"; priority = 10)]
        end
        r = with_hook(() -> get(c, list), "register_snippet_listing_buttons", listing_buttons)
        @test r.status == 200
        h = sn_html(r)
        # (the top-level button, then the one in the More menu, Wagtail's soup selections)
        i1 = findfirst("<li><a href=\"/custom-url\" class=\"button button-small button-secondary\">A useless top-level snippet listing button</a></li>", h)
        i2 = findfirst("<a href=\"/custom-url\">A useless snippet listing button inside the ", h)
        @test i1 !== nothing && i2 !== nothing && first(i1) < first(i2)
        @test occursin(r"data-controller=\"w-dropdown\"[^>]*><button[^>]*>More</button><div class=\"w-dropdown__content\">(<a [^>]*>[^<]*</a>)*<a href=\"/custom-url\">A useless snippet", h)
        # test_register_snippet_listing_buttons_hook_with_dropdown
        function dropdown_buttons(snippet, user, next_url = nothing)
            @test snippet == advert && user.id == u.id && next_url == list
            Any[ButtonWithDropdown(; label = "Moar pls!", buttons = Any[ListingButton("Alrighty", "/cheers"; priority = 10)], attrs = Dict("data-foo" => "bar"))]
        end
        r = with_hook(() -> get(c, list), "register_snippet_listing_buttons", dropdown_buttons)
        h = sn_html(r)
        @test count("<li><div data-controller=\"w-dropdown\"", h) == 2          # Default "More" button and the custom "Moar pls!" button
        @test occursin("<div data-controller=\"w-dropdown\" data-foo=\"bar\"><button type=\"button\" class=\"button button-small button-secondary\">Moar pls!</button>" *
                       "<div class=\"w-dropdown__content\"><a href=\"/cheers\">Alrighty</a></div></div>", h)
        @test !occursin(r"w-dropdown__content\">[^/]*<div data-controller=\"w-dropdown\"", h)       # (no nested dropdown)
        # test_construct_snippet_listing_buttons_hook
        h = sn_html(get(c, list))
        @test count("<li><div data-controller=\"w-dropdown\"", h) == 1
        @test occursin("<a href=\"/dummy-button\">Dummy Button</a>", h)
        # test_construct_snippet_listing_buttons_hook_contains_default_buttons
        delete_url = sn_rev("wagtailsnippets_tests_advert:delete"; pk = sn_quote(advert))
        function hide_delete(buttons, snippet, user)
            @test length(buttons) == 4          # Edit, delete, dummy button, copy button
            filter!(b -> b.url != delete_url, buttons)
            @test length(buttons) == 3
        end
        r = with_hook(() -> get(c, list), "construct_snippet_listing_buttons", hide_delete)
        @test r.status == 200 && !occursin(delete_url, sn_html(r))
        # test_dropdown_not_rendered_when_no_child_buttons_exist
        r = with_hook(() -> get(c, list), "construct_snippet_listing_buttons", (buttons, snippet, user) -> empty!(buttons))
        @test !occursin("<ul class=\"actions\">", sn_html(r))
        # test_use_latest_draft_as_title
        snippet = create(ST.DraftStateModel; text = "Draft-enabled Foo, Published")
        publish!(save_revision!(snippet))
        snippet.text = "Draft-enabled Bar, In Draft"
        save_revision!(snippet)
        r = get(c, sn_rev("wagtailsnippets_tests_draftstatemodel:list"))
        edit_url = sn_rev("wagtailsnippets_tests_draftstatemodel:edit"; pk = sn_quote(snippet))
        @test assert_contains(r, "<a href=\"$edit_url\"><span id=\"snippet_$(sn_quote(snippet))_title\">Draft-enabled Bar, In Draft</span></a>"; html = true)
        # test_use_fallback_for_blank_string_representation
        snippet = create(ST.DraftStateModel; text = "", live = false)
        r = get(c, sn_rev("wagtailsnippets_tests_draftstatemodel:list"))
        edit_url = sn_rev("wagtailsnippets_tests_draftstatemodel:edit"; pk = sn_quote(snippet))
        @test assert_contains(r, "<a href=\"$edit_url\"><span id=\"snippet_$(sn_quote(snippet))_title\">DraftStateModel object ($(snippet.pk))</span></a>"; html = true)
        # test_use_fallback_for_blank_title_field
        snippet = create(ST.FullFeaturedSnippet; text = "", live = false)
        r = get(c, reverse_url("cmsadmin:some_namespace:list"))
        edit_url = reverse_url("cmsadmin:some_namespace:edit"; pk = sn_quote(snippet))
        @test assert_contains(r, "<a href=\"$edit_url\"><span id=\"snippet_$(sn_quote(snippet))_title\">(blank)</span></a>"; html = true)
        # test_bulk_action_rendered (the footer's buttons: `next` is the form's, not in their URLs)
        h = sn_html(get(c, list))
        buttons = collect(eachmatch(r"<button[^>]*formaction=\"([^\"]*)\"[^>]*data-bulk-action-button", h))
        @test !isempty(buttons)
        @test JuangoCMS.admin_url("wagtail_bulk_action"; app_label = "cmstests", model_name = "advert", action = "delete") in [m.captures[1] for m in buttons]
        @test all(m -> !occursin("next=", m.captures[1]), buttons)
    end
    sn_block() do
        c, u = sn_login()
        list = sn_rev("wagtailsnippets_tests_advert:list")
        # get_with_limited_permissions (not a test in Wagtail: no test_ prefix; ported as it means)
        u = sn_demote!(u)
        @test get(c, list).status == 302
        # get_with_edit_permission_only
        Juango.add!(u.user_permissions, sn_perm(CT.Advert, "change_advert"))
        r = get(c, list)
        @test r.status == 200
        @test assert_contains(r, "<p>There are no adverts to display.</p>"; html = true)
        @test !occursin(sn_rev("wagtailsnippets_tests_advert:add"), sn_html(r))
    end
end

# (TestLocaleFeaturesOnList: in cms_translations_snippets.jl)

@testset "TestListViewOrdering" begin
    sn_block() do
        for i in 1:9
            advert = create(CT.Advert; text = "$("a"^i)dvert $i")
            draft = create(ST.DraftStateModel; text = "$("d"^i)raft $i", live = false)
            if i % 2 == 0
                create(ModelLogEntry; content_type = get_for_model(CT.Advert), label = "Test Advert", action = "wagtail.create",
                       timestamp = timezone_now(), object_id = string(advert.pk))
                publish!(save_revision!(draft))
            end
        end
        c, _ = sn_login()
        # test_listing_orderable_columns_with_no_mixin (the Updated column of a model without revisions: its log entries')
        list = sn_rev("wagtailsnippets_tests_advert:list")
        r = get(c, list)
        @test r.status == 200
        @test occursin("<th><a href=\"$list?ordering=_updated_at\">Updated</a></th>", sn_html(r))
        @test !occursin("<a href=\"$list?ordering=live\">Status</a>", sn_html(r))
        # test_listing_orderable_columns_with_draft_state_mixin
        list = sn_rev("wagtailsnippets_tests_draftstatemodel:list")
        r = get(c, list)
        @test r.status == 200
        @test occursin("<th><a href=\"$list?ordering=_updated_at\">Updated</a></th>", sn_html(r))
        @test occursin("<th><a href=\"$list?ordering=live\">Status</a></th>", sn_html(r))
        # test_order_by_updated_at_with_no_mixin
        alist = sn_rev("wagtailsnippets_tests_advert:list")
        aupdated(o) = (try getproperty(o, :_updated_at) catch; nothing end)       # (the annotation)
        r = get(c, alist * "?ordering=_updated_at")
        @test r.status == 200
        objs = collect(r.context["page_obj"].object_list)
        @test aupdated(objs[1]) === nothing
        @test objs[end].text == "aaaaaaaadvert 8" && aupdated(objs[end]) !== nothing
        @test occursin(alist * "?ordering=-_updated_at", sn_html(r))
        r = get(c, alist * "?ordering=-_updated_at")
        @test r.status == 200
        objs = collect(r.context["page_obj"].object_list)
        @test objs[1].text == "aaaaaaaadvert 8" && aupdated(objs[1]) !== nothing
        @test occursin(alist * "?ordering=_updated_at", sn_html(r))
        # test_order_by_updated_at_with_draft_state_mixin
        updated(o) = o.latest_revision_id === nothing ? nothing : o.latest_revision.created_at
        r = get(c, list * "?ordering=_updated_at")
        @test r.status == 200
        objs = r.context["page_obj"].object_list
        @test updated(objs[1]) === nothing
        @test objs[end].text == "ddddddddraft 8" && updated(objs[end]) !== nothing
        @test occursin(list * "?ordering=-_updated_at", sn_html(r))
        r = get(c, list * "?ordering=-_updated_at")
        objs = r.context["page_obj"].object_list
        @test objs[1].text == "ddddddddraft 8" && updated(objs[1]) !== nothing
        @test occursin(list * "?ordering=_updated_at", sn_html(r))
        # test_order_by_live
        r = get(c, list * "?ordering=live")
        objs = r.context["page_obj"].object_list
        @test objs[1].live == false && objs[end].live == true
        @test occursin(list * "?ordering=-live", sn_html(r))
        r = get(c, list * "?ordering=-live")
        objs = r.context["page_obj"].object_list
        @test objs[1].live == true && objs[end].live == false
        @test occursin(list * "?ordering=live", sn_html(r))
    end
end

@testset "TestSnippetListViewWithSearchableSnippet" begin
    sn_block() do
        c, _ = sn_login()
        a = create(ST.SearchableSnippet; text = "Hello")
        b = create(ST.SearchableSnippet; text = "World")
        cc = create(ST.SearchableSnippet; text = "Hello World")
        list = sn_rev("wagtailsnippets_snippetstests_searchablesnippet:list")
        items(r) = collect(r.context["page_obj"].object_list)
        # test_simple
        r = get(c, list)
        @test r.status == 200 && "cms/admin/snippets/index.html" in r.templates
        @test all(in(items(r)), [a, b, cc])
        @test !occursin("This field is required.", sn_html(r))
        # test_empty_q
        r = get(c, list; data = Dict("q" => ""))
        @test all(in(items(r)), [a, b, cc]) && !occursin("This field is required.", sn_html(r))
        # test_is_searchable
        @test get(c, list).context["search_form"] isa Juango.Form
        # test_search_hello
        r = get(c, list; data = Dict("q" => "Hello"))
        @test a in items(r) && !(b in items(r)) && cc in items(r)
        # test_search_world_autocomplete
        r = get(c, list; data = Dict("q" => "wor"))
        @test !(a in items(r)) && b in items(r) && cc in items(r)
    end
end
# (TestSnippetListViewWithNonAutocompleteSearchableSnippet: the search backends' autocomplete warning)

@testset "TestSnippetListViewWithCustomPrimaryKey" begin
    sn_block() do
        c, _ = sn_login()
        ss = [create(ST.StandardSnippetWithCustomPrimaryKey; snippet_id = "snippet/0$i", text = "Hello") for i in 1:3]
        # test_simple
        r = get(c, sn_rev("wagtailsnippets_snippetstests_standardsnippetwithcustomprimarykey:list"))
        @test r.status == 200 && "cms/admin/snippets/index.html" in r.templates
        @test all(in(collect(r.context["page_obj"].object_list)), ss)
    end
end

# --- test_chooser_block.py -----------------------------------------------------------------------------------------------

@testset "TestSnippetChooserBlock" begin
    sn_block(; fixture = true) do
        test_advert = get(objects(CT.Advert); text = "test_advert")
        # test_serialize
        block = SnippetChooserBlock(CT.Advert)
        @test get_prep_value(block, test_advert) == test_advert.id
        @test get_prep_value(block, nothing) === nothing
        # test_deserialize
        @test to_python(block, test_advert.id) == test_advert
        @test to_python(block, nothing) === nothing
        # test_to_python_with_uuid_primary_key
        ub = SnippetChooserBlock(ST.AdvertWithCustomUUIDPrimaryKey)
        ua = create(ST.AdvertWithCustomUUIDPrimaryKey; text = "test_advert")
        @test to_python(ub, string(ua.pk)) == ua
        # test_bulk_to_python_with_uuid_primary_key
        @test bulk_to_python(ub, [string(ua.pk)]) == [ua]
        # test_reference_model_by_string
        @test to_python(SnippetChooserBlock("cmstests.Advert"), test_advert.id) == test_advert
        # test_adapt (Wagtail's telepath adapter: here the block's widget and options)
        b = SnippetChooserBlock(CT.Advert; help_text = "pick an advert, any advert", description = "An advert to be displayed on the sidebar.")
        w = JuangoCMS.snippet_chooser_widget(b)
        @test w isa AdminSnippetChooser && w.model === CT.Advert
        @test block_option(b, :icon) == "snippet" && JuangoCMS.block_required(b)
        @test occursin("pick an advert, any advert", Juango.render_form(b, nothing, "test_snippetchooserblock"))
        # test_form_response
        @test value_from_datadict(block, Dict("advert" => string(test_advert.id)), Dict(), "advert") == test_advert
        @test value_from_datadict(block, Dict("advert" => ""), Dict(), "advert") === nothing
        # test_clean
        required_block = SnippetChooserBlock(CT.Advert)
        nonrequired_block = SnippetChooserBlock(CT.Advert; required = false)
        @test Juango.clean(required_block, test_advert) == test_advert
        @test_throws ValidationError Juango.clean(required_block, nothing)
        @test Juango.clean(nonrequired_block, test_advert) == test_advert
        @test Juango.clean(nonrequired_block, nothing) === nothing
        # (test_deconstruct: blocks aren't in JuangoCMS's migrations)
        # test_extract_references
        @test collect(extract_references(block, test_advert)) == [(CT.Advert, string(test_advert.id), "", "")]
        @test isempty(extract_references(block, nothing))
        # test_exception_on_non_snippet_model
        @test_throws Juango.ImproperlyConfigured JuangoCMS.snippet_chooser_widget(SnippetChooserBlock(CT.EventCategory))
    end
end

@testset "TestSnippetChooserBlockWithCustomPrimaryKey" begin
    sn_block(; fixture = true) do
        test_advert = get(objects(ST.AdvertWithCustomPrimaryKey); pk = "advert/01")
        block = SnippetChooserBlock(ST.AdvertWithCustomPrimaryKey)
        # test_serialize
        @test get_prep_value(block, test_advert) == test_advert.pk
        @test get_prep_value(block, nothing) === nothing
        # test_deserialize
        @test to_python(block, test_advert.pk) == test_advert
        @test to_python(block, nothing) === nothing
        # test_adapt
        b = SnippetChooserBlock(ST.AdvertWithCustomPrimaryKey; help_text = "pick an advert, any advert", description = "An advert to be displayed on the footer.")
        w = JuangoCMS.snippet_chooser_widget(b)
        @test w isa AdminSnippetChooser && w.model === ST.AdvertWithCustomPrimaryKey
        # test_form_response
        @test value_from_datadict(block, Dict("advertwithcustomprimarykey" => string(test_advert.pk)), Dict(), "advertwithcustomprimarykey") == test_advert
        @test value_from_datadict(block, Dict("advertwithcustomprimarykey" => ""), Dict(), "advertwithcustomprimarykey") === nothing
        # test_clean
        @test Juango.clean(block, test_advert) == test_advert
        @test_throws ValidationError Juango.clean(block, nothing)
        nonrequired_block = SnippetChooserBlock(ST.AdvertWithCustomPrimaryKey; required = false)
        @test Juango.clean(nonrequired_block, test_advert) == test_advert
        @test Juango.clean(nonrequired_block, nothing) === nothing
    end
end

# --- test_chooser_widget.py ---------------------------------------------------------------------------------------------

@testset "TestAdminSnippetChooserWidget" begin
    sn_block() do
        # test_adapt (Wagtail's telepath adapter: here the widget's HTML, as the adapter's first argument)
        h = string(Juango.render(AdminSnippetChooser(CT.Advert), "__NAME__", nothing))
        @test occursin("<input type=\"hidden\" name=\"__NAME__\" id=\"__NAME__\" value=\"\">", h)
        @test occursin("Choose advert", h)
    end
end

# --- test_chooser_panel.py ----------------------------------------------------------------------------------------------

@testset "TestSnippetChooserPanel" begin
    sn_block(; fixture = true) do
        advert_text = "Test advert text"
        test_snippet = create(ST.SnippetChooserModel; advert = create(CT.Advert; text = advert_text))
        handler = JuangoCMS.model_edit_handler(ST.SnippetChooserModel)
        form = page_form(ST.SnippetChooserModel; instance = test_snippet, handler = handler)
        panel = only(p for p in JuangoCMS.field_panels(handler) if p.field_name === :advert)
        # test_render_html
        field_html = render_panel(panel, form; instance = test_snippet)
        @test occursin(advert_text, field_html)
        @test occursin("Choose advert", field_html) && occursin("Choose another advert", field_html)
        @test occursin("icon icon-snippet icon", field_html)
        # test_render_as_empty_field
        empty_ = ST.SnippetChooserModel()
        field_html = render_panel(panel, page_form(ST.SnippetChooserModel; instance = empty_, handler = handler); instance = empty_)
        @test occursin("Choose advert", field_html) && occursin("Choose another advert", field_html)
        # test_render_js (Wagtail's SnippetChooser telepath JS: here the chooser's URL, for the editor's script)
        @test occursin("data-chooser-url=\"$(sn_rev("wagtailsnippetchoosers_tests_advert:choose"))\"", render_panel(panel, form; instance = test_snippet))
        # test_target_model_autodetected
        f2 = page_form(ST.SnippetChooserModel; handler = ObjectList([FieldPanel(:advert)]))
        w = only(f for f in f2.fields if f.name === :advert).widget
        @test w isa AdminSnippetChooser && w.model === CT.Advert
    end
end

@testset "TestSnippetChooserPanelWithCustomPrimaryKey" begin
    sn_block(; fixture = true) do
        advert_text = "Test advert text"
        test_snippet = create(ST.SnippetChooserModelWithCustomPrimaryKey;
                              advertwithcustomprimarykey = create(ST.AdvertWithCustomPrimaryKey; advert_id = "advert/02", text = advert_text))
        handler = JuangoCMS.model_edit_handler(ST.SnippetChooserModelWithCustomPrimaryKey)
        form = page_form(ST.SnippetChooserModelWithCustomPrimaryKey; instance = test_snippet, handler = handler)
        panel = only(p for p in JuangoCMS.field_panels(handler) if p.field_name === :advertwithcustomprimarykey)
        # test_render_html
        field_html = render_panel(panel, form; instance = test_snippet)
        @test occursin(advert_text, field_html)
        @test occursin("Choose advert with custom primary key", field_html) && occursin("Choose another advert with custom primary key", field_html)
        # test_render_as_empty_field
        empty_ = ST.SnippetChooserModelWithCustomPrimaryKey()
        field_html = render_panel(panel, page_form(ST.SnippetChooserModelWithCustomPrimaryKey; instance = empty_, handler = handler); instance = empty_)
        @test occursin("Choose advert with custom primary key", field_html) && occursin("Choose another advert with custom primary key", field_html)
        # test_render_js
        @test occursin("data-chooser-url=\"$(sn_rev("wagtailsnippetchoosers_tests_advertwithcustomprimarykey:choose"))\"", field_html)
        # test_target_model_autodetected
        f2 = page_form(ST.SnippetChooserModelWithCustomPrimaryKey; handler = ObjectList([FieldPanel(:advertwithcustomprimarykey)]))
        w = only(f for f in f2.fields if f.name === :advertwithcustomprimarykey).widget
        @test w isa AdminSnippetChooser && w.model === ST.AdvertWithCustomPrimaryKey
    end
end
