# The v3 API's whoami, schema discovery, sites, locales and redirects endpoints (src/api/misc_v3.jl), and the v2 API's
# per-endpoint authentication (src/api/views.jl), with Wagtail's tests ported: wagtail/api/v3/tests/test_whoami.py,
# test_schema_discovery.py and test_sites.py, wagtail/locales/tests/test_v3_api.py and
# wagtail/contrib/redirects/tests/test_v3_api.py; and docs/advanced_topics/api/v2/configuration.md's Authentication example.
# Differences, each noted where it is: Wagtail's demosite.json is the test fixture here; a user "without permissions"
# has the editor's access only (Juango's users have none by default either); Wagtail's labels ("wagtailcore.Page",
# "tests.SimplePage") are Juango's ("cms.Page", "cmstests.SimplePage").
# julia --project=test lib/JuangoCMS/test/cms_api_v3_misc.jl   (from Juango's root; see test/setup.jl)
@isdefined(V3_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_v3_setup.jl"))
@isdefined(RD_SETUP_DONE) || include(joinpath(@__DIR__, "cms_redirects_setup.jl"))

"The API's block with the locales and redirects apps installed (Wagtail's test settings)."
xm_block(f; kw...) = sx_v3_block(; kw...) do
    override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmslocales", "cmsredirects"])) do
        f()
    end
end
xm_put(c, url, data) = Juango.body_request(c, "PUT", url, Juango.JSON.json(data); content_type = "application/json")
xm_delete(c, url) = Juango.body_request(c, "DELETE", url, ""; content_type = "application/json")
"A user with these permissions (codenames, any app), and a client with a token of theirs."
function xm_user_client(username, codenames...)
    u = cms_user(username)
    # (the redirects app's permissions, as its migrate makes them: another test file's database rebuild may have dropped them)
    Juango.update_permissions!(Any[JuangoCMS.Redirect])
    for code in codenames
        # (the CMS's permission: Juango's own sites and redirects apps have view_site, view_redirect, ... too)
        Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = code, content_type__app_label__startswith = "cms"))
    end
    (sx_v3_client(reload_user(u)), u)
end

# --- whoami --------------------------------------------------------------------------------------------------------------------

@testset "TestWhoAmI" begin
    xm_block() do
        url = sx_v3_url("whoami")
        # test_anonymous_401
        sx_v3_problem(get(Client(), url); status = 401)
        # test_superuser
        c, u = sx_v3_superclient()
        d = sx_v3_json(get(c, url))
        @test d["user"]["username"] == Juango.get_username(u) && d["user"]["is_superuser"] === true && d["groups"] == []
        @test d["user"]["id"] == string(u.pk)
        # test_editor_role
        g = create(Juango.Group; name = "cmstest API editors")
        ed = cms_user("cmstest-editor")
        Juango.add!(ed.groups, g)
        d = sx_v3_json(get(sx_v3_client(ed), url))
        @test d["user"]["username"] == "cmstest-editor" && d["user"]["is_superuser"] === false
        @test d["groups"] == ["cmstest API editors"]
        @test haskey(d["profile"], "avatar_url")
        # test_revoked_token_401
        tok, plaintext = create_api_token!(; user = u, name = "revoked")
        revoke_api_token!(tok)
        sx_v3_problem(get(Client(; headers = Dict("Authorization" => "Bearer " * plaintext)), url); status = 401)
        # (a session doesn't authenticate the API)
        sc = Client(); force_login!(sc, u)
        sx_v3_problem(get(sc, url); status = 401)
    end
end

# --- schema discovery ------------------------------------------------------------------------------------------------------------

const XM_PAGE_READ_SCHEMA_FIELDS = Set(["id", "title", "meta"])
const XM_PAGE_READ_META_SCHEMA_FIELDS = Set(["type", "warnings", "detail_url", "html_url", "slug", "first_published_at", "locale", "parent",
                                             "alias_of", "show_in_menus", "seo_title", "search_description"])

@testset "TestV3SchemaDiscovery" begin
    xm_block() do
        c, _ = sx_v3_superclient()
        # test_anonymous_returns_401
        sx_v3_problem(get(Client(), sx_v3_url("list_schemas")); status = 401)
        # test_list_content_types
        r = get(c, sx_v3_url("list_schemas"))
        @test r.status == 200
        d = sx_v3_json(r)
        names = [e["name"] for e in d["types"]]
        @test sx_v3_label(Page) in names && sx_v3_label(CT.SimplePage) in names
        @test any(e -> e["name"] == sx_v3_label(Page) && e["label"] == "page", d["types"])
        @test sx_v3_label(get_image_model()) in names && sx_v3_label(get_document_model()) in names
        @test sx_v3_label(SxV3Tests.SxV3RichSnippet) in names              # (a snippet with api_fields)
        # test_get_pages_schema
        r = get(c, sx_v3_url("get_schema_for_type"; type_name = sx_v3_label(Page)))
        @test r.status == 200
        d = sx_v3_json(r)
        @test Set(keys(d["read"]["properties"])) == XM_PAGE_READ_SCHEMA_FIELDS
        @test Set(keys(d["read"]["\$defs"]["PageMetaSchema"]["properties"])) == XM_PAGE_READ_META_SCHEMA_FIELDS
        @test d["create"] == Dict("description" => "Not available.") && d["patch"] == Dict("description" => "Not available.")
        # test_get_specific_page_type_schema_includes_create_schema
        d = sx_v3_json(get(c, sx_v3_url("get_schema_for_type"; type_name = sx_v3_label(CT.SimplePage))))
        @test haskey(d["create"]["properties"], "title") && haskey(d["create"]["properties"], "slug")
        # test_get_specific_page_type_schema_includes_patch_schema
        @test haskey(d["patch"]["properties"], "title") && haskey(d["patch"]["properties"], "slug")
        meta_any_of = d["patch"]["properties"]["meta"]["anyOf"]
        @test length(meta_any_of) == 2 && meta_any_of[2] == Dict("type" => "null")
        meta_def = last(split(meta_any_of[1]["\$ref"], "/"))
        @test !haskey(d["patch"]["\$defs"][meta_def]["properties"], "parent_id")
        @test !("meta" in get(d["patch"], "required", String[]))
        # (each \$ref is to the schema's own \$defs)
        refs = [m.captures[1] for m in eachmatch(r"\"\$ref\":\"#/\$defs/([^\"]+)\"", text(get(c, sx_v3_url("get_schema_for_type"; type_name = sx_v3_label(CT.SimplePage)))))]
        @test all(n -> haskey(d["read"]["\$defs"], n) || haskey(d["create"]["\$defs"], n) || haskey(d["patch"]["\$defs"], n), refs)
        # test_unknown_type_returns_404
        sx_v3_problem(get(c, sx_v3_url("get_schema_for_type"; type_name = "nope")); status = 404)
        # (the OpenAPI document lists the new endpoints)
        paths = keys(sx_v3_json(get(Client(), sx_v3_url("openapi-json")))["paths"])
        @test all(p -> "/api/v3/" * p in paths, ["whoami/", "schema/", "schema/{type_name}/", "sites/", "sites/{site_id}/", "locales/",
                                               "redirects/", "redirects/find/", "redirects/{redirect_id}/"])
    end
end

# --- sites -------------------------------------------------------------------------------------------------------------------------

const XM_SITE_FIELDS = Set(["id", "hostname", "port", "site_name", "root_page_id", "is_default_site"])

@testset "TestV3Site (listing, detail)" begin
    xm_block(; fixture = true) do
        url = sx_v3_url("list_sites")
        # test_anonymous_returns_401
        sx_v3_problem(get(Client(), url); status = 401)
        c, _ = sx_v3_superclient()
        r = get(c, url)
        @test r.status == 200                                              # test_authenticated_returns_200
        d = sx_v3_json(r)
        @test haskey(d, "count") && haskey(d, "items")                     # test_response_fields
        @test all(s -> Set(keys(s)) == XM_SITE_FIELDS, d["items"])
        @test d["count"] == count(objects(JuangoCMS.Site))                # test_count_matches_database
        @test length(d["items"]) <= 20                                     # test_default_limit_is_20
        # test_user_with_any_site_permission_can_list
        vc, _ = xm_user_client("cmstest-viewer", "view_site")
        @test get(vc, url).status == 200
        # test_user_without_any_site_permission_gets_403
        nc, _ = xm_user_client("cmstest-noperms")
        sx_v3_problem(get(nc, url); status = 403)
        # TestV3SiteDetail
        site = get(objects(JuangoCMS.Site); is_default_site = true)
        durl = sx_v3_url("detail_site"; site_id = site.id)
        sx_v3_problem(get(Client(), durl); status = 401)
        r = get(c, durl)
        @test r.status == 200
        d = sx_v3_json(r)
        @test Set(keys(d)) == XM_SITE_FIELDS
        @test d["id"] == site.id && d["hostname"] == site.hostname && d["port"] == site.port && d["root_page_id"] == site.root_page_id
        @test d["is_default_site"] === true
        sx_v3_problem(get(nc, durl); status = 403)
        sx_v3_problem(get(c, sx_v3_url("detail_site"; site_id = 999999)); status = 404)
    end
end

@testset "TestV3SiteCreate" begin
    xm_block(; fixture = true) do
        root = get(objects(Page); depth = 1)
        valid = Dict("hostname" => "new.example.com", "port" => 80, "site_name" => "New Site", "root_page_id" => root.id, "is_default_site" => false)
        url = sx_v3_url("create_site")
        sx_v3_problem(sx_v3_post(Client(), url, valid); status = 401)
        c, _ = sx_v3_superclient()
        # test_create_invalidates_site_root_paths_cache (warmed first)
        JuangoCMS.site_root_paths()
        @test JuangoCMS.cache_get(JuangoCMS.SITE_ROOT_PATHS_CACHE_KEY) !== nothing
        n = count(objects(JuangoCMS.Site))
        r = sx_v3_post(c, url, valid)
        @test r.status == 201                                              # test_superuser_can_create
        @test count(objects(JuangoCMS.Site)) == n + 1
        d = sx_v3_json(r)
        @test Set(keys(d)) == XM_SITE_FIELDS && d["hostname"] == "new.example.com"
        @test JuangoCMS.cache_get(JuangoCMS.SITE_ROOT_PATHS_CACHE_KEY) === nothing
        # test_user_without_add_permission_gets_403
        nc, _ = xm_user_client("cmstest-noperms")
        sx_v3_problem(sx_v3_post(nc, url, merge(valid, Dict("hostname" => "x.example.com"))); status = 403)
        # test_user_with_add_permission_can_create
        ac, _ = xm_user_client("cmstest-adder", "add_site")
        @test sx_v3_post(ac, url, merge(valid, Dict("hostname" => "adder.example.com"))).status == 201
        # test_duplicate_hostname_port_returns_422
        existing = get(objects(JuangoCMS.Site); is_default_site = true)
        sx_v3_problem(sx_v3_post(c, url, merge(valid, Dict("hostname" => existing.hostname, "port" => existing.port))); status = 422)
        # test_two_default_sites_returns_422
        sx_v3_problem(sx_v3_post(c, url, merge(valid, Dict("hostname" => "default2.example.com", "is_default_site" => true))); status = 422)
        # test_invalid_root_page_id_returns_422
        sx_v3_problem(sx_v3_post(c, url, merge(valid, Dict("hostname" => "bad.example.com", "root_page_id" => 999999))); status = 422)
        # test_hostname_is_lowercased
        r = sx_v3_post(c, url, merge(valid, Dict("hostname" => "UPPER.Example.COM")))
        @test r.status == 201 && sx_v3_json(r)["hostname"] == "upper.example.com"
        # (logged, as Wagtail's create action)
        s = get(objects(JuangoCMS.Site); hostname = "new.example.com")
        @test exists(filter(objects(ModelLogEntry); action = "wagtail.create", object_id = string(s.id),
                            content_type_id = get_for_model(JuangoCMS.Site).id))
    end
end

@testset "TestV3SiteUpdate" begin
    xm_block(; fixture = true) do
        site = get(objects(JuangoCMS.Site); is_default_site = true)
        root = get(objects(Page); depth = 1)
        valid = Dict("hostname" => "updated.example.com", "port" => 80, "site_name" => "Updated", "root_page_id" => site.root_page_id, "is_default_site" => true)
        url = sx_v3_url("update_site"; site_id = site.id)
        sx_v3_problem(xm_put(Client(), url, valid); status = 401)
        c, _ = sx_v3_superclient()
        JuangoCMS.site_root_paths()
        r = xm_put(c, url, valid)
        @test r.status == 200                                              # test_superuser_can_update
        @test get(objects(JuangoCMS.Site); id = site.id).hostname == "updated.example.com"
        @test Set(keys(sx_v3_json(r))) == XM_SITE_FIELDS                   # test_response_fields
        @test JuangoCMS.cache_get(JuangoCMS.SITE_ROOT_PATHS_CACHE_KEY) === nothing   # test_update_invalidates_site_root_paths_cache
        nc, _ = xm_user_client("cmstest-noperms")
        sx_v3_problem(xm_put(nc, url, valid); status = 403)
        cc, _ = xm_user_client("cmstest-changer", "change_site")
        @test xm_put(cc, url, valid).status == 200
        sx_v3_problem(xm_put(c, sx_v3_url("update_site"; site_id = 999999), valid); status = 404)
        # test_is_default_site_conflict_returns_422
        second = create(JuangoCMS.Site; hostname = "second.example.com", port = 80, root_page = root, is_default_site = false)
        sx_v3_problem(xm_put(c, sx_v3_url("update_site"; site_id = second.id),
                             Dict("hostname" => "second.example.com", "port" => 80, "site_name" => "", "root_page_id" => root.id, "is_default_site" => true));
                      status = 422)
    end
end

@testset "TestV3SiteDelete" begin
    xm_block(; fixture = true) do
        root = get(objects(Page); depth = 1)
        mk() = create(JuangoCMS.Site; hostname = "todelete$(rand(1000:9999)).example.com", port = 80, site_name = "To Delete", root_page = root, is_default_site = false)
        s = mk()
        url(s) = sx_v3_url("delete_site"; site_id = s.id)
        sx_v3_problem(xm_delete(Client(), url(s)); status = 401)
        c, _ = sx_v3_superclient()
        JuangoCMS.site_root_paths()
        @test xm_delete(c, url(s)).status == 204                            # test_superuser_can_delete
        @test !exists(filter(objects(JuangoCMS.Site); id = s.id))
        @test JuangoCMS.cache_get(JuangoCMS.SITE_ROOT_PATHS_CACHE_KEY) === nothing
        s = mk()
        nc, _ = xm_user_client("cmstest-noperms")
        sx_v3_problem(xm_delete(nc, url(s)); status = 403)
        dc, _ = xm_user_client("cmstest-deleter", "delete_site")
        @test xm_delete(dc, url(s)).status == 204
        sx_v3_problem(xm_delete(c, sx_v3_url("delete_site"; site_id = 999999)); status = 404)
    end
end

# --- locales -----------------------------------------------------------------------------------------------------------------------

const XM_LOCALE_FIELDS = Set(["meta", "id", "language_code", "display_name", "is_bidi", "is_default"])
xm_locale_settings(f) = override_settings(f; LANGUAGE_CODE = "en", WAGTAIL_I18N_ENABLED = true,
                                          WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")],
                                          LANGUAGES = [("en", "English"), ("fr", "French")])

@testset "TestV3Locale" begin
    xm_block() do
        xm_locale_settings() do
            c, _ = sx_v3_superclient()
            nc, _ = xm_user_client("cmstest-noperms")
            # TestV3LocaleListing
            fr = create(Locale; language_code = "fr")
            url = sx_v3_url("list_locales")
            sx_v3_problem(get(Client(), url); status = 401)
            r = get(c, url)
            @test r.status == 200
            d = sx_v3_json(r)
            @test all(x -> Set(keys(x)) == XM_LOCALE_FIELDS, d["items"]) && d["count"] == count(objects(Locale))
            vc, _ = xm_user_client("cmstest-viewer", "view_locale")
            @test get(vc, url).status == 200
            sx_v3_problem(get(nc, url); status = 403)
            # TestV3LocaleDetail
            durl = sx_v3_url("detail_locale"; locale_id = fr.id)
            sx_v3_problem(get(Client(), durl); status = 401)
            d = sx_v3_json(get(c, durl))
            @test Set(keys(d)) == XM_LOCALE_FIELDS
            @test d["meta"]["type"] == sx_v3_label(Locale) && d["id"] == fr.id && d["language_code"] == "fr" && d["display_name"] == "French"
            @test d["is_bidi"] === false && d["is_default"] === false
            @test sx_v3_json(get(c, sx_v3_url("detail_locale"; locale_id = get(objects(Locale); language_code = "en").id)))["is_default"] === true
            sx_v3_problem(get(nc, durl); status = 403)
            sx_v3_problem(get(c, sx_v3_url("detail_locale"; locale_id = 999999)); status = 404)
            # TestV3LocaleDelete (test_superuser_can_delete), then TestV3LocaleCreate
            sx_v3_problem(xm_delete(Client(), durl); status = 401)
            sx_v3_problem(xm_delete(nc, durl); status = 403)
            @test xm_delete(c, durl).status == 204
            @test !exists(filter(objects(Locale); id = fr.id))
            curl = sx_v3_url("create_locale")
            sx_v3_problem(sx_v3_post(Client(), curl, Dict("language_code" => "fr")); status = 401)
            sx_v3_problem(sx_v3_post(nc, curl, Dict("language_code" => "fr")); status = 403)
            n = count(objects(Locale))
            r = sx_v3_post(c, curl, Dict("language_code" => "fr"))
            @test r.status == 201 && count(objects(Locale)) == n + 1
            d = sx_v3_json(r)
            @test Set(keys(d)) == XM_LOCALE_FIELDS && d["language_code"] == "fr"
            # test_duplicate_language_code_returns_422
            sx_v3_problem(sx_v3_post(c, curl, Dict("language_code" => "fr")); status = 422, detail_contains = "Validation failed",
                          errors = [Dict("type" => "invalid_choice", "loc" => ["language_code"],
                                         "msg" => "Select a valid choice. fr is not one of the available choices.")])
            # test_unsupported_language_code_returns_422
            sx_v3_problem(sx_v3_post(c, curl, Dict("language_code" => "xx")); status = 422, detail_contains = "Validation failed",
                          errors = [Dict("type" => "invalid_choice", "loc" => ["language_code"],
                                         "msg" => "Select a valid choice. xx is not one of the available choices.")])
            # test_user_with_add_permission_can_create
            delete!(filter(objects(Locale); language_code = "fr"))
            ac, _ = xm_user_client("cmstest-adder", "add_locale")
            @test sx_v3_post(ac, curl, Dict("language_code" => "fr")).status == 201
            # TestV3LocaleUpdate
            fr = get(objects(Locale); language_code = "fr")
            uurl = sx_v3_url("update_locale"; locale_id = fr.id)
            sx_v3_problem(xm_put(Client(), uurl, Dict("language_code" => "fr")); status = 401)
            r = xm_put(c, uurl, Dict("language_code" => "fr"))
            @test r.status == 200 && Set(keys(sx_v3_json(r))) == XM_LOCALE_FIELDS
            sx_v3_problem(xm_put(nc, uurl, Dict("language_code" => "fr")); status = 403)
            cc, _ = xm_user_client("cmstest-changer", "change_locale")
            @test xm_put(cc, uurl, Dict("language_code" => "fr")).status == 200
            sx_v3_problem(xm_put(c, sx_v3_url("update_locale"; locale_id = 999999), Dict("language_code" => "fr")); status = 404)
            # test_duplicate_language_code_returns_422 (update)
            sx_v3_problem(xm_put(c, uurl, Dict("language_code" => "en")); status = 422,
                          errors = [Dict("type" => "invalid_choice", "loc" => ["language_code"],
                                         "msg" => "Select a valid choice. en is not one of the available choices.")])
            # test_cannot_delete_locale_in_use
            root = Juango.add_root!(Page; title = "Root", slug = "root", live = true)
            add_child!(root, Page(; title = "French page", slug = "french-page", locale = fr))
            sx_v3_problem(xm_delete(c, uurl); status = 422, detail_contains = "Validation failed",
                          errors = [Dict("msg" => "This locale cannot be deleted because there are pages and/or other objects using it.")])
            @test exists(filter(objects(Locale); id = fr.id))
            # test_cannot_delete_last_locale
            delete!(filter(objects(Page); depth__gt = 1))
            delete!(filter(objects(Page); depth = 1))
            delete!(exclude(objects(Locale); id = fr.id))
            sx_v3_problem(xm_delete(c, uurl); status = 422, detail_contains = "Validation failed",
                          errors = [Dict("msg" => "This locale cannot be deleted because there are no other locales.")])
            @test exists(filter(objects(Locale); id = fr.id))
            dc, _ = xm_user_client("cmstest-deleter", "delete_locale")
            sx_v3_problem(xm_delete(c, sx_v3_url("delete_locale"; locale_id = 999999)); status = 404)
        end
    end
end

# --- redirects ---------------------------------------------------------------------------------------------------------------------

const XM_REDIRECT_FIELDS = Set(["id", "old_path", "site_id", "is_permanent", "redirect_page_id", "redirect_page_route_path", "redirect_link",
                                "automatically_created", "created_at", "location"])
xm_make_redirect(; kw...) = create(JuangoCMS.Redirect; old_path = "/test", redirect_link = "https://example.com/", kw...)

@testset "TestV3Redirect (listing, detail, find)" begin
    xm_block(; fixture = true) do
        delete!(objects(JuangoCMS.Redirect))
        xm_make_redirect(; old_path = "/one", redirect_link = "https://example.com/one/")
        xm_make_redirect(; old_path = "/two", redirect_link = "https://example.com/two/")
        lurl = sx_v3_url("list_redirects")
        listing(c; kw...) = sx_v3_json(get(c, lurl; data = Dict{String,Any}(string(k) => v for (k, v) in kw)))
        # test_anonymous_can_list_redirects
        r = get(Client(), lurl)
        @test r.status == 200 && sx_v3_json(r)["count"] == count(objects(JuangoCMS.Redirect))
        c, _ = sx_v3_superclient()
        d = listing(c)
        @test all(i -> Set(keys(i)) == XM_REDIRECT_FIELDS, d["items"]) && d["count"] == 2 && length(d["items"]) <= 20
        vc, _ = xm_user_client("cmstest-viewer", "view_redirect")
        @test get(vc, lurl).status == 200
        nc, _ = xm_user_client("cmstest-noperms")
        @test listing(nc)["count"] == 2                                     # test_user_without_redirect_permission_can_still_list
        d = listing(c; old_path = "/one")
        @test d["count"] == 1 && d["items"][1]["old_path"] == "/one"       # test_filter_by_old_path
        xm_make_redirect(; old_path = "/temp", is_permanent = false)
        d = listing(c; is_permanent = "false")
        @test d["count"] == 1 && d["items"][1]["old_path"] == "/temp"      # test_filter_by_is_permanent
        @test listing(c; not_a_field = "foo")["count"] == 3                 # test_filter_by_invalid_field_is_ignored
        paths = [i["old_path"] for i in listing(c; order = "old_path")["items"]]
        @test paths == sort(paths)
        paths = [i["old_path"] for i in listing(c; order = "-old_path")["items"]]
        @test paths == sort(paths; rev = true)
        # TestV3RedirectDetail
        red = xm_make_redirect(; old_path = "/old", redirect_link = "https://example.com/")
        durl(id) = sx_v3_url("detail_redirect"; redirect_id = id)
        r = get(Client(), durl(red.id))
        @test r.status == 200 && sx_v3_json(r)["id"] == red.id
        d = sx_v3_json(get(c, durl(red.id)))
        @test Set(keys(d)) == XM_REDIRECT_FIELDS
        @test d["old_path"] == "/old" && d["redirect_link"] == "https://example.com/" && d["location"] == "https://example.com/"
        @test d["site_id"] === nothing && d["is_permanent"] === true
        # test_location_of_page_redirect
        home = get(objects(JuangoCMS.Site); is_default_site = true).root_page
        target = add_child!(home, Page(; title = "Target", slug = "target"))
        pr = xm_make_redirect(; old_path = "/to-page", redirect_link = "", redirect_page = target)
        d = sx_v3_json(get(c, durl(pr.id)))
        @test d["redirect_page_id"] == target.id && d["location"] == "/target/"
        @test get(nc, durl(red.id)).status == 200
        sx_v3_problem(get(c, durl(999999)); status = 404)
        # TestV3RedirectFind
        furl = sx_v3_url("find_redirect")
        find(; kw...) = get(Client(), furl; data = Dict{String,Any}(string(k) => v for (k, v) in kw))
        sx_v3_problem(find(); status = 404, detail_contains = "No Redirect matches the given query.")
        @test assert_redirects(find(; id = red.id), durl(red.id) * "?"; fetch_redirect_response = false)
        sx_v3_problem(find(; id = 999999); status = 404)
        @test assert_redirects(find(; html_path = "/old"), durl(red.id) * "?"; fetch_redirect_response = false)
        sx_v3_problem(find(; html_path = "/no-such-path"); status = 404, detail_contains = "No Redirect matches the given query.")
        other = xm_make_redirect(; old_path = "/other", redirect_link = "https://example.com/other/")
        @test assert_redirects(find(; id = other.id, html_path = "/old"), durl(red.id) * "?"; fetch_redirect_response = false)
        @test find(; id = red.id).status == 302                             # test_anonymous_can_find
    end
end

@testset "TestV3Redirect (create, update, delete)" begin
    xm_block(; fixture = true) do
        delete!(objects(JuangoCMS.Redirect))
        valid = Dict("old_path" => "/new-old-path", "redirect_link" => "https://example.com/target/", "is_permanent" => true)
        curl = sx_v3_url("create_redirect")
        sx_v3_problem(sx_v3_post(Client(), curl, valid); status = 401)
        c, _ = sx_v3_superclient()
        r = sx_v3_post(c, curl, valid)
        @test r.status == 201 && count(objects(JuangoCMS.Redirect)) == 1
        d = sx_v3_json(r)
        @test Set(keys(d)) == XM_REDIRECT_FIELDS && d["old_path"] == "/new-old-path" && d["redirect_link"] == "https://example.com/target/"
        nc, _ = xm_user_client("cmstest-noperms")
        sx_v3_problem(sx_v3_post(nc, curl, merge(valid, Dict("old_path" => "/x"))); status = 403)
        ac, _ = xm_user_client("cmstest-adder", "add_redirect")
        @test sx_v3_post(ac, curl, merge(valid, Dict("old_path" => "/adder"))).status == 201
        # test_old_path_is_normalised
        r = sx_v3_post(c, curl, merge(valid, Dict("old_path" => "  /foo/bar/  ")))
        @test r.status == 201 && sx_v3_json(r)["old_path"] == "/foo/bar"
        # test_duplicate_old_path_and_site_returns_422
        sx_v3_problem(sx_v3_post(c, curl, valid); status = 422)
        # test_create_with_page_redirect
        page = first(order_by(filter(objects(Page); depth__gt = 1), "path"))
        r = sx_v3_post(c, curl, Dict("old_path" => "/to-page", "redirect_page_id" => page.id, "redirect_page_route_path" => "/sub/"))
        @test r.status == 201 && sx_v3_json(r)["redirect_page_id"] == page.id && sx_v3_json(r)["redirect_page_route_path"] == "/sub/"
        # test_create_with_site
        site = first(objects(JuangoCMS.Site))
        r = sx_v3_post(c, curl, merge(valid, Dict("old_path" => "/site-specific", "site" => site.id)))
        @test r.status == 201 && sx_v3_json(r)["site_id"] == site.id
        # (logged)
        rd = get(objects(JuangoCMS.Redirect); old_path = "/new-old-path")
        @test exists(filter(objects(ModelLogEntry); action = "wagtail.create", object_id = string(rd.id)))
        # TestV3RedirectUpdate
        orig = xm_make_redirect(; old_path = "/original", redirect_link = "https://example.com/")
        upd = Dict("old_path" => "/updated", "redirect_link" => "https://example.com/updated/", "is_permanent" => false)
        uurl(id) = sx_v3_url("update_redirect"; redirect_id = id)
        sx_v3_problem(xm_put(Client(), uurl(orig.id), upd); status = 401)
        r = xm_put(c, uurl(orig.id), upd)
        @test r.status == 200 && Set(keys(sx_v3_json(r))) == XM_REDIRECT_FIELDS
        o = get(objects(JuangoCMS.Redirect); id = orig.id)
        @test o.old_path == "/updated" && o.is_permanent == false
        sx_v3_problem(xm_put(nc, uurl(orig.id), upd); status = 403)
        cc, _ = xm_user_client("cmstest-changer", "change_redirect")
        @test xm_put(cc, uurl(orig.id), upd).status == 200
        sx_v3_problem(xm_put(c, uurl(999999), upd); status = 404)
        r = xm_put(c, uurl(orig.id), merge(upd, Dict("old_path" => "  /needs/normalising/  ")))
        @test r.status == 200 && sx_v3_json(r)["old_path"] == "/needs/normalising"
        # TestV3RedirectDelete
        del = xm_make_redirect(; old_path = "/to-delete")
        durl(id) = sx_v3_url("delete_redirect"; redirect_id = id)
        sx_v3_problem(xm_delete(Client(), durl(del.id)); status = 401)
        sx_v3_problem(xm_delete(nc, durl(del.id)); status = 403)
        @test xm_delete(c, durl(del.id)).status == 204 && !exists(filter(objects(JuangoCMS.Redirect); id = del.id))
        del = xm_make_redirect(; old_path = "/to-delete")
        dc, _ = xm_user_client("cmstest-deleter", "delete_redirect")
        @test xm_delete(dc, durl(del.id)).status == 204
        sx_v3_problem(xm_delete(c, durl(999999)); status = 404)
    end
end

# --- the v2 API's per-endpoint authentication (configuration.md's Authentication) ------------------------------------------------

abstract type XmPrivatePagesAPIViewSet <: PagesAPIViewSet end
JuangoCMS.api_permission_classes(::Type{XmPrivatePagesAPIViewSet}) = Any[APIIsAuthenticated()]
JuangoCMS.api_authentication_classes(::Type{XmPrivatePagesAPIViewSet}) = Any[APITokenAuthentication(), APISessionAuthentication()]
"Without the token's authentication first: a refusal is a 403, as DRF's (no challenge to send)."
abstract type XmSessionPagesAPIViewSet <: PagesAPIViewSet end
JuangoCMS.api_permission_classes(::Type{XmSessionPagesAPIViewSet}) = Any[APIIsAuthenticated()]
"Staff only."
abstract type XmStaffPagesAPIViewSet <: PagesAPIViewSet end
JuangoCMS.api_permission_classes(::Type{XmStaffPagesAPIViewSet}) = Any[APIIsAdminUser()]
const XM_V2_ROUTER = WagtailAPIRouter("xmapi")
register_endpoint!(XM_V2_ROUTER, "pages", XmPrivatePagesAPIViewSet)
register_endpoint!(XM_V2_ROUTER, "sessionpages", XmSessionPagesAPIViewSet)
register_endpoint!(XM_V2_ROUTER, "staffpages", XmStaffPagesAPIViewSet)
register_endpoint!(XM_V2_ROUTER, "images", ImagesAPIViewSet)
const XM_V2_URLCONF = Any[Juango.path("api/v2/", api_router_urls(XM_V2_ROUTER)), CMS_URLCONF...]

@testset "v2: per-endpoint authentication (api_permission_classes)" begin
    cms_block(; fixture = true, ROOT_URLCONF = XM_V2_URLCONF) do
        url = reverse_url("xmapi:pages:listing")
        # (anonymous: 401 with the token authentication's challenge, DRF's NotAuthenticated)
        r = get(Client(), url)
        @test r.status == 401
        @test Juango.JSON.parse(text(r)) == Dict("detail" => "Authentication credentials were not provided.")
        @test Juango.getheader(r, "WWW-Authenticate") == "Bearer"
        @test get(Client(), reverse_url("xmapi:pages:detail"; pk = first(filter(objects(Page); depth = 2)).id)).status == 401
        # (a token)
        u = cms_user("cmstest-editor")
        _, plaintext = create_api_token!(; user = u, name = "v2")
        r = get(Client(; headers = Dict("Authorization" => "Bearer " * plaintext)), url)
        @test r.status == 200 && haskey(Juango.JSON.parse(text(r)), "items")
        # (a bad token: 401, DRF's AuthenticationFailed)
        r = get(Client(; headers = Dict("Authorization" => "Bearer wagtail_nope")), url)
        @test r.status == 401 && Juango.JSON.parse(text(r)) == Dict("detail" => "Invalid token.")
        # (a session)
        sc = Client(); force_login!(sc, u)
        @test get(sc, url).status == 200
        # (another endpoint keeps the defaults: open to anyone)
        @test get(Client(), reverse_url("xmapi:images:listing")).status == 200
        # (without a challenging authentication first: 403, as DRF)
        r = get(Client(), reverse_url("xmapi:sessionpages:listing"))
        @test r.status == 403 && Juango.JSON.parse(text(r)) == Dict("detail" => "Authentication credentials were not provided.")
        @test get(sc, reverse_url("xmapi:sessionpages:listing")).status == 200
        # (the default authentication is the session's only: a token doesn't count)
        @test get(Client(; headers = Dict("Authorization" => "Bearer " * plaintext)), reverse_url("xmapi:sessionpages:listing")).status == 403
        # (IsAdminUser: a non-staff user is refused with DRF's PermissionDenied)
        r = get(sc, reverse_url("xmapi:staffpages:listing"))
        @test r.status == 403 && Juango.JSON.parse(text(r)) == Dict("detail" => "You do not have permission to perform this action.")
        u.is_staff = true; save!(u)
        @test get(sc, reverse_url("xmapi:staffpages:listing")).status == 200
    end
end
