# Wagtail's tests of translating in the editor, ported: wagtail/contrib/simple_translation/tests (test_views.py,
# test_forms.py, test_wagtail_hooks.py, test_migrations.py), and the locale parts of wagtail/admin/tests/pages
# (test_explorer_view.py TestLocaleSelector and test_filter_by_locale_and_search, test_edit_page.py and
# test_create_page.py TestLocaleSelector, TestLocaleSelectorOnRootPage, test_create_sets_locale_to_parent_locale).
# Left out: query counts of whole admin pages (TestPageListing's 43), log entries, TestSubmitSnippetTranslationWithDraftState
# (FullFeaturedSnippet isn't translatable in JuangoCMS's test models: TranslatableSnippet's tests cover the view), and
# the view classes' own methods (get_title, get_subtitle, get_object, get_success_url: here what the views show and do).
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))

# --- helpers (all named tr_: test files share one process) -------------------------------------------------------------

const TR_ST_LANGUAGES = [("en", "English"), ("fr", "French"), ("de", "German")]
"A block of simple translation's tests: English, French and German, WAGTAIL_I18N_ENABLED, Wagtail's initial pages."
tr_st_block(f; kw...) = tr_apps_block(; fixture = false, LANGUAGES = TR_ST_LANGUAGES, WAGTAIL_CONTENT_LANGUAGES = TR_ST_LANGUAGES,
                                 WAGTAIL_I18N_ENABLED = true, kw...) do
    tr_initial_pages()
    f()
end

"Simple translation's Utils.setUp: French and German homepages, an English blog index and post (TestPages)."
function tr_st_setup()
    en, fr, de = get(objects(Locale); language_code = "en"), create(Locale; language_code = "fr"), create(Locale; language_code = "de")
    en_home = specific(get(objects(Page); depth = 2))
    fr_home = copy_for_translation(en_home, fr)
    de_home = copy_for_translation(en_home, de)
    blog_index = add_child!(en_home, TR.TestPage(; title = "Blog", slug = "blog"))
    blog_post = add_child!(blog_index, TR.TestPage(; title = "Blog post", slug = "blog-post"))
    (; en, fr, de, en_home, fr_home, de_home, blog_index, blog_post)
end

tr_submit_url(page) = JuangoCMS.admin_url("submit_page_translation"; page_id = page.id)
"The editors' group of Wagtail's migrations: access to the editor, and the page permissions given at the root."
function tr_editors(perms...; name = "Editors")
    g = create(Juango.Group; name = "cmstest " * name)
    Juango.add!(g.permissions, get(objects(Juango.Permission); codename = "access_admin"))
    foreach(p -> grant_page_permission!(g, get(objects(Page); depth = 1), p), perms)
    g
end
tr_perm(codename) = get(objects(Juango.Permission); codename = codename)
tr_html(r) = text(r)

# --- test_migrations.py -------------------------------------------------------------------------------------------------

@testset "wagtail simple_translation test_migrations" begin
    tr_st_block() do
        # test_content_type_exists, test_permission_exists
        @test exists(filter(objects(Juango.ContentType); app_label = "cmssimpletranslation", model = "simpletranslation"))
        @test exists(filter(objects(Juango.Permission); codename = "submit_translation"))
        # (TestWagtailHooksPermission: the hook's queryset is that permission)
        @test collect(values_list(JuangoCMS.submit_translation_permissions(), :id; flat = true)) ==
              [get(objects(Juango.Permission); content_type__app_label = "cmssimpletranslation", codename = "submit_translation").id]
        # (TestWagtailHooksURLs)
        @test tr_submit_url((; id = 1)) == "/admin/translation/submit/page/1/"
        @test JuangoCMS.admin_url("submit_snippet_translation"; app_label = "foo", model_name = "bar", pk = 1) ==
              "/admin/translation/submit/snippet/foo/bar/1/"
    end
end

# --- test_forms.py: TestSubmitPageTranslation ----------------------------------------------------------------------------

@testset "wagtail simple_translation test_forms" begin
    tr_st_block() do
        s = tr_st_setup()
        f(p) = JuangoCMS.submit_translation_form(p)
        # test_include_subtree
        @test f(s.blog_post).form[:include_subtree].field.widget isa Juango.HiddenInput
        bf = f(s.blog_index).form[:include_subtree].field
        @test bf.widget isa Juango.CheckboxInput && Juango.label(bf) == "Include subtree (1 page)"
        @test Juango.label(f(s.en_home).form[:include_subtree].field) == "Include subtree (2 pages)"
        # test_locales_queryset
        lcodes(p) = collect(values_list(f(p).form[:locales].field.related.queryset, :language_code; flat = true))
        @test lcodes(s.en_home) == [] && lcodes(s.blog_index) == ["de", "fr"] && lcodes(s.blog_post) == ["de", "fr"]
        # test_select_all
        @test f(s.en_home).form[:select_all].field.widget isa Juango.HiddenInput
        @test f(s.blog_index).form[:select_all].field.widget isa Juango.CheckboxInput
        # test_locale_disabled
        w = f(s.blog_post).form[:locales].field.widget
        @test w.disabled_values == [s.de.id, s.fr.id]
        @test occursin("<label class=\"disabled\"><input type=\"checkbox\" name=\"None\" value=\"$(s.de.id)\" disabled> German</label>",
                       string(Juango.render(w, "None", nothing)))
        # test_locale_help_text
        norm(x) = replace(strip(string(x)), r"\s+" => " ")
        @test norm(f(s.blog_post).form[:locales].field.help_text) ==
              "Some locales are disabled because some parent pages are not translated.<br><a href=\"/admin/translation/submit/page/$(s.blog_index.id)/\">Translate the parent pages.</a>"
        # test_hide_submit
        @test f(s.blog_post).show_submit == false
        copy_for_translation(s.blog_index, s.de)
        @test norm(f(s.blog_post).form[:locales].field.help_text) ==
              "A locale is disabled because a parent page is not translated.<br><a href=\"/admin/translation/submit/page/$(s.blog_index.id)/\">Translate the parent page.</a>"
        @test f(s.blog_post).show_submit == true
    end
end

# --- test_views.py ----------------------------------------------------------------------------------------------------------

@testset "wagtail simple_translation test_views: TestSubmitTranslationView, TestSubmitPageTranslationView" begin
    tr_st_block() do
        en, fr, de = get(objects(Locale)), create(Locale; language_code = "fr"), create(Locale; language_code = "de")
        en_home = get(objects(Page); depth = 2)
        url = tr_submit_url(en_home)
        # test_form_in_context_data
        c = Client(); cms_login(c)
        r = get(c, url)
        @test r.status == 200 && r.context["form"] isa JuangoCMS.SubmitTranslationForm
        @test "cms/admin/simple_translation/submit_translation.html" in r.templates      # (test_template_name)
        @test occursin("Translate page", text(r)) && occursin(JuangoCMS.admin_display_title(en_home), text(r))   # (test_title, test_get_subtitle)
        # test_dispatch_as_anon
        @test tr_redirects(get(Client(), url), "/admin/login/?next=$url")
        # test_dispatch_as_user_without_perm
        g = tr_editors()
        grant_page_permission!(g, en_home, "change")
        u = cms_user("cmstest-editor"; groups = ["cmstest Editors"])
        c2 = Client(); force_login!(c2, u)
        r = get(c2, url)
        @test r.status == 302 && cms_messages(c2, r) == ["Sorry, you do not have permission to access this area."]
        # test_as_user_with_perm
        Juango.add!(u.user_permissions, tr_perm("submit_translation"))
        force_login!(c2, reload_user(u))
        @test get(c2, url).status == 200
        # test_as_user_with_perm_to_submit_translation_but_not_edit_page
        t = cms_user("cmstest-other"; access_admin = true)
        Juango.add!(t.user_permissions, tr_perm("submit_translation"))
        c3 = Client(); force_login!(c3, reload_user(t))
        r = get(c3, url)
        @test r.status == 302 && cms_messages(c3, r) == ["Sorry, you do not have permission to access this area."]
    end
    tr_st_block() do
        s = tr_st_setup()
        c = Client(); cms_login(c)
        url = tr_submit_url(s.blog_index)
        # test_submit_page_translation_view_test_get
        @test get(c, url).context["form"] isa JuangoCMS.SubmitTranslationForm
        # test_submit_page_translation_view_test_post_invalid
        r = post(c, url, Dict{String,Any}())
        @test r.status == 200 && r.context["form"].form.errors == Dict(:locales => ["This field is required."])
        # test_submit_page_translation_view_test_post_single_locale
        r = post(c, url, Dict("locales" => [string(s.de.id)], "include_subtree" => "True"))
        translated = get_translation(s.blog_index, s.de.id)
        @test tr_redirects(r, JuangoCMS.admin_url("edit"; page_id = translated.id))
        @test "The page 'Blog' was successfully created in German" in cms_messages(c, r)
    end
    tr_st_block() do
        # test_submit_page_translation_view_escapes_title_in_confirmation_message
        s = tr_st_setup()
        s.blog_index.title = "<img src=x onerror=alert(4242)>"
        s.blog_index.draft_title = s.blog_index.title
        save!(s.blog_index)
        c = Client(); cms_login(c)
        r = post(c, tr_submit_url(s.blog_index), Dict("locales" => [string(s.de.id)], "include_subtree" => "True"))
        r = get(c, Juango.getheader(r, "Location"))
        @test occursin("The page &#x27;&lt;img src=x onerror=alert(4242)&gt;&#x27; was successfully created in German", text(r))
    end
    tr_st_block() do
        # test_submit_page_translation_view_test_post_multiple_locales
        s = tr_st_setup()
        add_child!(s.blog_post, Page(; title = "Blog post sub", slug = "blog-post-sub"))
        data = Dict("locales" => [string(s.de.id), string(s.fr.id)], "include_subtree" => "True")
        c = Client(; raise_request_exception = true); cms_login(c)
        @test_throws ParentNotTranslatedError post(c, tr_submit_url(s.blog_post), data)
        r = post(c, tr_submit_url(s.blog_index), data)
        @test tr_redirects(r, "/admin/pages/$(s.en_home.id)/")
        @test cms_messages(c, r) == ["The page 'Blog' was successfully created in 2 locales"]
        # (the subtree too: the post and its child page, in both trees)
        @test has_translation(get(objects(Page); id = s.blog_post.id), s.fr) && has_translation(get(objects(Page); id = s.blog_post.id), s.de)
        # test_submit_page_translation_view_multiple_locales_escapes_title_in_confirmation_message
        s.blog_post.title = s.blog_post.draft_title = "<img src=x onerror=alert(4242)>"
        save!(s.blog_post)
        p2 = add_child!(s.en_home, TR.TestPage(; title = "<img src=x onerror=alert(4242)>", slug = "xss"))
        r = post(c, tr_submit_url(p2), Dict("locales" => [string(s.de.id), string(s.fr.id)]))
        @test occursin("The page &#x27;&lt;img src=x onerror=alert(4242)&gt;&#x27; was successfully created in 2 locales",
                       text(get(c, Juango.getheader(r, "Location"))))
    end
    tr_st_block() do
        # test_as_editor_without_descendant_edit_permission
        s = tr_st_setup()
        editors = tr_editors("add")
        Juango.add!(editors.permissions, tr_perm("submit_translation"))
        u = cms_user("cmstest-editor"; groups = ["cmstest Editors"])
        s.blog_index.owner = u; save!(s.blog_index)
        s.blog_post.owner = cms_user("cmstest-other"); save!(s.blog_post)
        c = Client(); force_login!(c, reload_user(u))
        url = tr_submit_url(s.blog_index)
        r = get(c, url)
        @test r.status == 200
        isf = r.context["form"].form[:include_subtree]
        @test isf.field.widget isa Juango.HiddenInput && get(r.context["form"].form.initial, :include_subtree, false) == false
        r = post(c, url, Dict("locales" => [string(s.de.id)], "include_subtree" => "True"))
        @test r.status == 302 && cms_messages(c, r) == ["Sorry, you do not have permission to access this area."]
        @test count(get_children(get(objects(Page); id = s.de_home.id))) == 0
        r = post(c, url, Dict("locales" => [string(s.de.id)], "include_subtree" => "False"))
        translated = first(get_children(get(objects(Page); id = s.de_home.id)))
        @test tr_redirects(r, JuangoCMS.admin_url("edit"; page_id = translated.id))
        @test count(get_children(translated)) == 0
    end
end

@testset "wagtail simple_translation test_views: TestSubmitSnippetTranslationView" begin
    tr_st_block() do
        en, fr = get(objects(Locale)), create(Locale; language_code = "fr")
        snippet = create(TR.TranslatableSnippet; text = "Hello world", locale = en)
        url = JuangoCMS.admin_url("submit_snippet_translation"; app_label = "snippetstests", model_name = "translatablesnippet", pk = snippet.id)
        translator = cms_user("cmstest-other"; access_admin = true)
        Juango.add!(translator.user_permissions, tr_perm("submit_translation"))
        # test_as_user_with_perm_to_submit_translation_but_not_edit_snippet
        c = Client(); force_login!(c, reload_user(translator))
        r = get(c, url)
        @test r.status == 302 && cms_messages(c, r) == ["Sorry, you do not have permission to access this area."]
        # test_as_user_with_perm
        Juango.add!(translator.user_permissions, tr_perm("change_translatablesnippet"))
        force_login!(c, reload_user(translator))
        r = get(c, url)
        @test r.status == 200 && occursin("Translate translatable snippet", text(r))      # (test_get_title)
        # (test_get_object: an unknown model is a 404)
        c2 = Client(); cms_login(c2)
        @test get(c2, JuangoCMS.admin_url("submit_snippet_translation"; app_label = "some_app", model_name = "some_model", pk = 1)).status == 404
        # (test_get_success_url_for_single_locale, test_get_success_message: what the view does)
        r = post(c2, url, Dict("locales" => [string(fr.id)]))
        fr_snippet = get_translation(snippet, fr)
        @test fr_snippet.text == "Hello world" && fr_snippet.translation_key == snippet.translation_key
        @test tr_redirects(r, reverse_url("cmsadmin:wagtailsnippets_snippetstests_translatablesnippet:edit"; pk = fr_snippet.id))
        @test cms_messages(c2, r) == ["Successfully created French for translatable snippet 'TranslatableSnippet object ($(snippet.id))'"]
    end
end

@testset "wagtail simple_translation test_views: TestPageTreeSync, TestPageListing" begin
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        en, fr, de = get(objects(Locale)), create(Locale; language_code = "fr"), create(Locale; language_code = "de")
        en_home = get(objects(Page); depth = 2)
        copy_for_translation(en_home, fr); copy_for_translation(en_home, de)
        # test_hook_function_registered
        @test JuangoCMS.simple_translation_after_create_page in get_hooks("after_create_page")
        # test_alias_created_after_page_saved
        blog = add_child!(en_home, TR.TestPage(; title = "Blog", slug = "blog"))
        JuangoCMS.simple_translation_after_create_page(nothing, blog)
        @test specific(get_translation(blog, fr).alias_of) == blog && specific(get_translation(blog, de).alias_of) == blog
        # test_page_sync_disabled
        override_settings(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = false) do
            blog2 = add_child!(en_home, TR.TestPage(; title = "Blog", slug = "blog2"))
            JuangoCMS.simple_translation_after_create_page(nothing, blog2)
            @test !has_translation(blog2, fr) && !has_translation(blog2, de)
        end
    end
    tr_st_block() do
        # TestPageListing: test_translate_button_displayed
        create(Locale; language_code = "fr"); create(Locale; language_code = "de")
        en_home = get(objects(Page); depth = 2)
        pages = [add_child!(en_home, TR.TestPage(; title = "Foo $i", slug = "foo-$i")) for i in 0:9]
        c = Client(); cms_login(c)
        r = get(c, JuangoCMS.admin_url("explore"; parent_page_id = en_home.id))
        m = match(Regex("<a href=\"" * tr_submit_url(pages[1]) * "\"[^>]*>(.*?)</a>"), text(r))
        @test m !== nothing && strip(replace(m[1], r"<[^>]+>" => "")) == "Translate" && occursin("<svg class=\"icon icon-globe\"", m[1])
    end
end

# --- test_wagtail_hooks.py --------------------------------------------------------------------------------------------------

@testset "wagtail simple_translation test_wagtail_hooks: buttons and the cascade hook" begin
    tr_st_block() do
        s = tr_st_setup()
        # test_page_listing_more_buttons
        buttons(p, u) = JuangoCMS.simple_translation_page_listing_buttons(p, u)
        root = get(objects(Page); depth = 1)
        jos = cms_user("cmstest-other")
        @test buttons(root, jos) == []
        @test buttons(s.en_home, jos) == []                      # (no permission)
        tr_editors("add", "change")
        henk = cms_user("cmstest-editor"; groups = ["cmstest Editors"])
        Juango.add!(henk.user_permissions, tr_perm("submit_translation"))
        henk = reload_user(henk)
        @test buttons(s.en_home, henk) == []                     # (translated into every locale)
        b = buttons(s.blog_post, henk)
        @test length(b) == 1 && b[1] isa JuangoCMS.Button
        # test_snippet_buttons
        snippet = create(TR.TranslatableSnippet; text = "Test Snippet")
        u = cms_user("cmstest-admin")
        sb(u) = Any[b for h in get_hooks("register_snippet_listing_buttons") for b in h(snippet, u)]
        @test isempty(sb(u))
        Juango.add!(u.user_permissions, tr_perm("submit_translation"))
        bs = sb(reload_user(u))
        @test length(bs) == 1 && bs[1].kind === :menu && bs[1].label == "Translate"
        @test bs[1].url == JuangoCMS.admin_url("submit_snippet_translation"; app_label = "snippetstests", model_name = "translatablesnippet", pk = snippet.id)
        @test bs[1].attrs["icon"] == "globe"                    # (Wagtail's icon_name)
        # TestConstructSyncedPageTreeListHook: test_double_registered_hook
        h = (pages, action) -> nothing
        with_hook("construct_translated_pages_to_cascade_actions", h) do
            @test length(get_hooks("construct_translated_pages_to_cascade_actions")) == 2
        end
        # test_page_tree_sync_on, test_missing_hook_action
        override_settings(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
            r = JuangoCMS.simple_translation_cascade(Any[s.en_home], "unpublish")
            @test r isa AbstractDict && length(r) == 1
            @test JuangoCMS.simple_translation_cascade(Any[s.en_home], "") isa AbstractDict
            # (TestDeletingTranslatedPages: test_construct_translated_pages_to_cascade_actions_when_deleting)
            r = JuangoCMS.simple_translation_cascade(Any[s.en_home], "delete")
            @test r isa AbstractDict && length(r) == 1
        end
        # test_page_tree_sync_off
        override_settings(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = false) do
            @test JuangoCMS.simple_translation_cascade(Any[s.en_home], "unpublish") === nothing
        end
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_other_l10n_pages_were_unpublished
        s = tr_st_setup()
        c = Client(); cms_login(c)
        fr_home = get(objects(Page); id = s.fr_home.id)
        fr_home.live = true; save!(fr_home)
        @test get(objects(Page); id = s.en_home.id).live && get(objects(Page); id = s.fr_home.id).live
        r = post(c, JuangoCMS.admin_url("unpublish"; page_id = s.en_home.id), Dict("include_descendants" => ""))
        @test r.status == 302
        @test !get(objects(Page); id = s.en_home.id).live && !get(objects(Page); id = s.fr_home.id).live
    end
end

@testset "wagtail simple_translation test_wagtail_hooks: TestMovingTranslatedPages" begin
    move_url(p, d) = JuangoCMS.admin_url("move_confirm"; page_to_move_id = p.id, destination_id = d.id)
    parent_id(p) = get_parent(get(objects(Page); id = p.id)).id
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_move_translated_pages
        s = tr_st_setup()
        c = Client(); cms_login(c)
        copy_for_translation(s.blog_index, s.fr); copy_for_translation(s.blog_index, s.de)
        fr_post, de_post = copy_for_translation(s.blog_post, s.fr), copy_for_translation(s.blog_post, s.de)
        @test parent_id(s.blog_post) == s.blog_index.id
        originals = [p.id for p in get_translations(s.blog_index)]
        @test parent_id(fr_post) in originals && parent_id(de_post) in originals
        @test post(c, move_url(s.blog_post, s.en_home), Dict{String,Any}()).status == 302
        homes = [p.id for p in get_translations(s.en_home)]
        @test parent_id(fr_post) in homes && parent_id(de_post) in homes
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = false) do
        # test_unmovable_translation_pages
        s = tr_st_setup()
        c = Client(); cms_login(c)
        copy_for_translation(s.blog_index, s.fr); copy_for_translation(s.blog_index, s.de)
        fr_post, de_post = copy_for_translation(s.blog_post, s.fr), copy_for_translation(s.blog_post, s.de)
        originals = [p.id for p in get_translations(s.blog_index)]
        @test post(c, move_url(s.blog_post, s.en_home), Dict{String,Any}()).status == 302
        @test parent_id(s.blog_post) == s.en_home.id
        @test parent_id(fr_post) in originals && parent_id(de_post) in originals
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_move_translated_pages_with_missing_destination_translation
        s = tr_st_setup()
        c = Client(); cms_login(c)
        fr_index = copy_for_translation(s.blog_index, s.fr)
        fr_post = copy_for_translation(s.blog_post, s.fr)
        new_parent = add_child!(s.en_home, TR.TestPage(; title = "New parent", slug = "new-parent"))
        @test post(c, move_url(s.blog_post, new_parent), Dict{String,Any}()).status == 302
        @test parent_id(s.blog_post) == new_parent.id && parent_id(fr_post) == fr_index.id
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_translation_count_in_context
        s = tr_st_setup()
        c = Client(); cms_login(c)
        copy_for_translation(s.blog_index, s.fr); copy_for_translation(s.blog_index, s.de)
        copy_for_translation(s.blog_post, s.fr)
        copy_for_translation(s.blog_post, s.de; alias = true)
        r = get(c, move_url(s.blog_post, s.en_home))
        @test r.status == 200 && r.context["translations_to_move_count"] == 1
        @test occursin("This will also move one translation of this page and its child pages", text(r))
    end
end

@testset "wagtail simple_translation test_wagtail_hooks: TestDeletingTranslatedPages" begin
    delete_url(p) = JuangoCMS.admin_url("delete"; page_id = p.id)
    page_exists(p) = exists(filter(objects(Page); id = p.id))
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_delete_translated_pages
        s = tr_st_setup()
        c = Client(); cms_login(c)
        copy_for_translation(s.blog_index, s.fr)
        fr_post = copy_for_translation(s.blog_post, s.fr)
        @test post(c, delete_url(s.blog_post), Dict{String,Any}()).status == 302
        @test !page_exists(fr_post)
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_delete_confirmation_template
        s = tr_st_setup()
        c = Client(); cms_login(c)
        copy_for_translation(s.blog_index, s.fr)
        copy_for_translation(s.blog_post, s.fr)
        create_alias!(s.blog_post; parent = s.blog_index, update_slug = "alias-page-slug", skip_permission_checks = true)
        r = get(c, delete_url(s.blog_post))
        @test r.status == 200 && r.context["translation_count"] == 1 && r.context["translation_descendant_count"] == 0
        @test occursin("Deleting this page will also delete 1 translation of this page.", text(r))
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_deleting_page_with_divergent_translation_tree
        s = tr_st_setup()
        c = Client(); cms_login(c)
        en_new_parent = add_child!(s.en_home, TR.TestPage(; title = "Test Parent", slug = "test-parent"))
        copy_for_translation(s.blog_index, s.fr)
        fr_post = copy_for_translation(s.blog_post, s.fr)
        fr_new_parent = copy_for_translation(en_new_parent, s.fr)
        move_page!(specific(get(objects(Page); id = fr_post.id)), get(objects(Page); id = fr_new_parent.id), "last-child")
        @test get_parent(get(objects(Page); id = fr_post.id)).id == fr_new_parent.id
        @test get_parent(get(objects(Page); id = s.blog_post.id)).id == s.blog_index.id
        @test post(c, delete_url(s.blog_post), Dict{String,Any}()).status == 302
        @test !page_exists(s.blog_post) && page_exists(fr_post)
        @test get_parent(get(objects(Page); id = fr_post.id)).id == fr_new_parent.id
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_alias_pages_when_deleting_source_page
        s = tr_st_setup()
        c = Client(); cms_login(c)
        new_page = create_alias!(s.blog_post; parent = s.blog_index, update_slug = "sample-slug", skip_permission_checks = true)
        @test get_parent(new_page).id == s.blog_index.id && new_page.alias_of_id == s.blog_post.id
        @test post(c, delete_url(s.blog_post), Dict{String,Any}()).status == 302
        @test !page_exists(s.blog_post) && page_exists(new_page)
    end
    tr_st_block(; WAGTAILSIMPLETRANSLATION_SYNC_PAGE_TREE = true) do
        # test_translation_alias_pages_when_deleting_source_page
        s = tr_st_setup()
        c = Client(); cms_login(c)
        fr_index = copy_for_translation(s.blog_index, s.fr)
        fr_post = copy_for_translation(s.blog_post, s.fr; alias = true)
        @test fr_post.alias_of_id == s.blog_post.id && get_parent(fr_post).id == fr_index.id
        @test fr_post.alias_of_id in [p.id for p in get_translations(fr_post)] && fr_post.locale.language_code == "fr"
        en_root = first(filter(objects(Page); depth__gt = 1, locale_id = s.en.id))
        fr_root = first(filter(objects(Page); depth__gt = 1, locale_id = s.fr.id))
        @test s.blog_post.id in [p.id for p in get_descendants(en_root)] && fr_post.id in [p.id for p in get_descendants(fr_root)]
        @test post(c, delete_url(s.blog_post), Dict{String,Any}()).status == 302
        @test !page_exists(s.blog_post) && !page_exists(fr_post)
        @test !(s.blog_post.id in [p.id for p in get_descendants(en_root)]) && !(fr_post.id in [p.id for p in get_descendants(fr_root)])
    end
end

# --- wagtail/admin/tests/pages: the locale selectors, the explorer's locale filter ------------------------------------------

@testset "wagtail admin pages: TestLocaleSelector (explorer, edit, create)" begin
    tr_setup_selector() = begin
        events = page_at("/home/events/")
        fr = create(Locale; language_code = "fr")
        (events, fr, copy_for_translation(events, fr; copy_parents = true))
    end
    for i18n in (true, false)
        tr_block(; WAGTAIL_I18N_ENABLED = i18n) do
            events, fr, fr_events = tr_setup_selector()
            christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
            fr_christmas = copy_for_translation(christmas, fr; copy_parents = true)
            c = Client(); cms_login(c)
            # test_explorer_view TestLocaleSelector: test_locale_selector, test_locale_selector_not_present_when_i18n_disabled
            h = text(get(c, JuangoCMS.admin_url("explore"; parent_page_id = events.id)))
            link = "<a href=\"$(JuangoCMS.admin_url("explore"; parent_page_id = fr_events.id))\" lang=\"fr\">French</a>"
            @test occursin("id=\"status-sidebar-english\"", h) == i18n && occursin("Switch locales", h) == i18n && occursin(link, h) == i18n
            # test_edit_page TestLocaleSelector: test_locale_selector, test_locale_selector_not_present_when_i18n_disabled
            h = text(get(c, JuangoCMS.admin_url("edit"; page_id = christmas.id)))
            @test occursin("id=\"status-sidebar-english\"", h) == i18n
            @test occursin("href=\"$(JuangoCMS.admin_url("edit"; page_id = fr_christmas.id))\"", h) == i18n
            @test !occursin("Page Locale:", h)
            # test_create_page TestLocaleSelector: test_locale_selector, test_locale_selector_not_present_when_i18n_disabled
            h = text(get(c, JuangoCMS.admin_url("add"; app = "cmstests", model = "eventpage", parent_page_id = events.id)))
            @test occursin("id=\"status-sidebar-english\"", h) == i18n
            @test occursin("href=\"$(JuangoCMS.admin_url("add"; app = "cmstests", model = "eventpage", parent_page_id = fr_events.id))\"", h) == i18n
        end
    end
    tr_block(; WAGTAIL_I18N_ENABLED = true) do
        # test_locale_dropdown_not_present_without_permission_to_edit, test_locale_selector_not_present_without_permission_to_add
        events, fr, fr_events = tr_setup_selector()
        christmas = get(objects(CT.EventPage); url_path = "/home/events/christmas/")
        fr_christmas = copy_for_translation(christmas, fr; copy_parents = true)
        g = create(Juango.Group; name = "cmstest Moderators")
        grant_page_permission!(g, page_at("/home/events/"), "change")
        grant_page_permission!(g, page_at("/home/events/"), "add")
        u = cms_user("cmstest-moderator"; access_admin = true, groups = ["cmstest Moderators"])
        c = Client(); force_login!(c, reload_user(u))
        h = text(get(c, JuangoCMS.admin_url("edit"; page_id = christmas.id)))
        @test occursin("id=\"status-sidebar-english\"", h) && !occursin("href=\"$(JuangoCMS.admin_url("edit"; page_id = fr_christmas.id))\"", h)
        h = text(get(c, JuangoCMS.admin_url("add"; app = "cmstests", model = "eventpage", parent_page_id = events.id)))
        @test occursin("id=\"status-sidebar-english\"", h)
        @test !occursin("href=\"$(JuangoCMS.admin_url("add"; app = "cmstests", model = "eventpage", parent_page_id = fr_events.id))\"", h)
    end
end

@testset "wagtail admin pages: TestLocaleSelectorOnRootPage, test_create_sets_locale_to_parent_locale" begin
    for i18n in (true, false)
        tr_block(; WAGTAIL_I18N_ENABLED = i18n) do
            root = get(objects(Page); depth = 1)
            create(Locale; language_code = "fr")
            c = Client(); cms_login(c)
            add = JuangoCMS.admin_url("add"; app = "cmstests", model = "simplepage", parent_page_id = root.id)
            # test_locale_selector, test_locale_selector_not_present_when_i18n_disabled
            h = text(get(c, add))
            @test occursin("id=\"status-sidebar-english\"", h) == i18n
            @test occursin("href=\"$add?locale=fr\"", h) == i18n && !occursin("href=\"$add?locale=en\"", h)
            @test !occursin("Page Locale:", h)
            if i18n
                # test_locale_selector_selected
                r = get(c, add * "?locale=fr")
                h = text(r)
                @test occursin("id=\"status-sidebar-french\"", h) && occursin("<input type=\"hidden\" name=\"locale\" value=\"fr\">", h)
                @test occursin("href=\"$add?locale=en\"", h) && !occursin("href=\"$add?locale=fr\"", h)
                @test r.context["page"].locale.language_code == "fr"
                # (the page is made in that locale)
                r = post(c, add, Dict("title" => "Accueil", "slug" => "accueil", "content" => "x", "locale" => "fr"))
                @test r.status == 302 && get(objects(Page); slug = "accueil").locale.language_code == "fr"
            end
        end
    end
    tr_block() do
        # test_create_sets_locale_to_parent_locale
        fr = create(Locale; language_code = "fr")
        fr_home = add_child!(get(objects(Page); depth = 1), Page(; title = "Home", slug = "home-fr", locale = fr))
        c = Client(); cms_login(c)
        r = get(c, JuangoCMS.admin_url("add"; app = "cmstests", model = "simplepage", parent_page_id = fr_home.id))
        @test r.context["page"].locale == fr
    end
end

@testset "wagtail admin pages test_explorer_view: test_filter_by_locale_and_search" begin
    tr_block(; WAGTAIL_I18N_ENABLED = true) do
        home = page_at("/home/")
        child = add_child!(home, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello"))
        fr = create(Locale; language_code = "fr")
        copy_for_translation(home, fr; copy_parents = true)
        c = Client(); cms_login(c)
        r = get(c, JuangoCMS.admin_url("explore"; parent_page_id = home.id) * "?locale=en&q=hello")
        @test r.status == 200 && child.id in [p["id"] for p in r.context["pages"]]
        m = match(r"<div class=\"w-active-filters\">.*?<span class=\"w-pill__content\">(.*?)</span>.*?data-w-swap-src-value=\"([^\"]*)\".*?data-w-swap-reflect-value=\"true\""s, text(r))
        @test m !== nothing && m[1] == "Locale: English" && !occursin("locale=en", m[2])
    end
end
