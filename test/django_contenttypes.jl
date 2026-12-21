# Django's contenttypes tests, and the proxy-model parts of its auth tests, ported (#227): tests/contenttypes_tests
# (the content type cache and generic keys are in django_orm.jl), tests/auth_tests/test_migrations.py and
# test_management.py's proxy permissions (#522), tests/proxy_models' content types and permissions.
# julia --project=test test/django_contenttypes.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

# auth_tests/models/proxy.py
@model struct DcxConcrete
    Meta(table = "dcx_concrete", app_label = "auth_tests")
end
@model struct DcxProxy <: DcxConcrete
    Meta(proxy = true, permissions = [("display_proxys", "May display proxys information")])
end
@model struct DcxUserProxy <: User
    Meta(proxy = true, app_label = "auth_tests", permissions = [("use_different_app_label", "May use a different app label")])
end
redirect_stdout(devnull) do
    ms = [DcxConcrete, DcxProxy, DcxUserProxy]
    Juango.sync_models!(ms); append!(PORT_MODELS, [DcxConcrete])     # (not the user proxy: port_block would empty auth_user)
    Juango.update_contenttypes!(); Juango.update_permissions!(ms)
end
"Run the auth migration 0003's function (Django's update_proxy_model_permissions), its output returned."
dcx_update_proxy(; reverse = false) = sprint(io -> Juango.update_proxy_permissions!(; reverse, io))
dcx_reload(u) = get(User; pk = u.pk)

@testset "django auth_tests: proxy models' permissions under their own content type (#522)" begin
    # test_management.CreatePermissionsTests.test_permission_with_proxy_content_type_created
    @test exists(filter(Permission; content_type__model = "dcxuserproxy", content_type__app_label = "auth_tests", codename = "add_dcxuserproxy"))
    @test !exists(filter(Permission; content_type = get_for_model(User), codename = "add_dcxuserproxy"))
    # proxy_models.ProxyModelTests.test_permissions_created
    p = get(Permission; name = "May display proxys information")
    @test p.content_type == get_for_model(DcxProxy; for_concrete_model = false)
    # test_content_type: the concrete model's by default, the proxy's own on request; migrate makes the proxy's
    @test get_for_model(DcxProxy) == get_for_model(DcxConcrete)
    @test exists(filter(ContentType; app_label = "auth_tests", model = "dcxproxy"))
    @test Juango.model_class(get_for_model(DcxProxy; for_concrete_model = false)) === DcxProxy
    # perm_name: the proxy's own app label and name, as the admin checks
    @test Juango.perm_name(DcxUserProxy, "change") == "auth_tests.change_dcxuserproxy"
    @test Juango.perm_name(DcxProxy, :view) == "auth_tests.view_dcxproxy"
end

# test_migrations: permissions made as before Django 2.2 (under the concrete model's content type), then migrated
function dcx_old_perms(M, codes)
    delete!(filter(Permission; content_type = get_for_model(M; for_concrete_model = false)))
    ct = get_for_model(M)
    delete!(filter(Permission; content_type = ct, codename__in = first.(codes)))
    [create(Permission; content_type = ct, codename = c, name = n) for (c, n) in codes]
end
const DCX_USERPROXY_PERMS = [("add_dcxuserproxy", "Can add userproxy"), ("use_different_app_label", "May use a different app label")]
const DCX_PROXY_PERMS = [("add_dcxproxy", "Can add proxy"), ("display_proxys", "May display proxys information")]

@testset "django auth_tests test_migrations: ProxyModelWithDifferentAppLabelTests (#522)" begin
    port_block() do
        concrete = get_for_model(DcxUserProxy)
        own = get_for_model(DcxUserProxy; for_concrete_model = false)
        # test_proxy_model_permissions_contenttype
        perms = dcx_old_perms(DcxUserProxy, DCX_USERPROXY_PERMS)
        @test all(p -> p.content_type == concrete, perms)
        dcx_update_proxy()
        @test all(p -> get(Permission; pk = p.pk).content_type == own, perms)
        # test_user_has_now_proxy_model_permissions
        perms = dcx_old_perms(DcxUserProxy, DCX_USERPROXY_PERMS)
        user = create_user("dcx_user1")
        add!(user.user_permissions, perms...)
        user = dcx_reload(user)
        for p in perms
            @test has_perm(user, "auth." * p.codename) && !has_perm(user, "auth_tests." * p.codename)
        end
        dcx_update_proxy()
        user = dcx_reload(user)
        for p in perms
            @test !has_perm(user, "auth." * p.codename) && has_perm(user, "auth_tests." * p.codename)
        end
        # test_migrate_backwards, test_user_keeps_same_permissions_after_migrating_backward
        perms = dcx_old_perms(DcxUserProxy, DCX_USERPROXY_PERMS)
        user = create_user("dcx_user2")
        add!(user.user_permissions, perms...)
        dcx_update_proxy(); dcx_update_proxy(reverse = true)
        @test all(p -> get(Permission; pk = p.pk).content_type == concrete, perms)
        user = dcx_reload(user)
        for p in perms
            @test has_perm(user, "auth." * p.codename) && !has_perm(user, "auth_tests." * p.codename)
        end
        # (the permissions of the concrete User model aren't moved)
        @test get(Permission; codename = "add_user").content_type == concrete
    end
    delete!(filter(User; username__startswith = "dcx_user"))
    delete!(filter(Permission; content_type = get_for_model(User), codename__in = first.(DCX_USERPROXY_PERMS)))
    Juango.update_permissions!([DcxUserProxy])
end

@testset "django auth_tests test_migrations: ProxyModelWithSameAppLabelTests (#522)" begin
    port_block() do
        concrete = get_for_model(DcxProxy)
        own = get_for_model(DcxProxy; for_concrete_model = false)
        # test_proxy_model_permissions_contenttype
        perms = dcx_old_perms(DcxProxy, DCX_PROXY_PERMS)
        @test all(p -> p.content_type == concrete, perms)
        dcx_update_proxy()
        @test all(p -> get(Permission; pk = p.pk).content_type == own, perms)
        # test_user_still_has_proxy_model_permissions
        perms = dcx_old_perms(DcxProxy, DCX_PROXY_PERMS)
        user = create_user("dcx_user3")
        add!(user.user_permissions, perms...)
        @test all(p -> has_perm(dcx_reload(user), "auth_tests." * p.codename), perms)
        dcx_update_proxy()
        @test all(p -> has_perm(dcx_reload(user), "auth_tests." * p.codename), perms)
        # test_migrate_backwards, test_user_keeps_same_permissions_after_migrating_backward
        perms = dcx_old_perms(DcxProxy, DCX_PROXY_PERMS)
        add!(user.user_permissions, perms...)
        dcx_update_proxy(); dcx_update_proxy(reverse = true)
        @test all(p -> get(Permission; pk = p.pk).content_type == concrete, perms)
        @test all(p -> has_perm(dcx_reload(user), "auth_tests." * p.codename), perms)
        # test_migrate_with_existing_target_permission: a reminder to audit them, the old ones left where they were
        perms = dcx_old_perms(DcxProxy, DCX_PROXY_PERMS)
        for (c, n) in DCX_PROXY_PERMS
            create(Permission; content_type = own, codename = c, name = n)
        end
        out = dcx_update_proxy()
        @test occursin("A problem arose migrating proxy model permissions", out)
        @test occursin("auth_tests_dcxconcrete to auth_tests_dcxproxy", out)
        @test all(p -> get(Permission; pk = p.pk).content_type == concrete, perms)
    end
    delete!(filter(User; username__startswith = "dcx_user"))
    delete!(filter(Permission; content_type = get_for_model(DcxConcrete), codename__in = first.(DCX_PROXY_PERMS)))
    Juango.update_permissions!([DcxProxy])
end

@testset "auth migration 0003_update_proxy_permissions (#522)" begin
    g = Juango.Migrations.build_graph(["auth", "contenttypes"])
    @test haskey(g.nodes, ("auth", "0003_update_proxy_permissions"))
    @test ("contenttypes", "0001_initial") in g.nodes[("auth", "0003_update_proxy_permissions")].dependencies
end

# contenttypes_tests/models.py: objects with and without get_absolute_url, and related to Site
@model struct DcvAuthor
    name = CharField(max_length = 100)
    Meta(table = "dcv_author", app_label = "contenttypes_tests")
end
Juango.get_absolute_url(a::DcvAuthor) = "/authors/$(a.id)/"
@model struct DcvArticle
    title = CharField(max_length = 100)
    slug = SlugField()
    author = ForeignKey(DcvAuthor, on_delete = :CASCADE)
    date_created = DateTimeField()
    Meta(table = "dcv_article", app_label = "contenttypes_tests")
end
@model struct DcvSchemeIncludedURL
    url = URLField(max_length = 100)
    Meta(table = "dcv_schemeincludedurl", app_label = "contenttypes_tests")
end
Juango.get_absolute_url(o::DcvSchemeIncludedURL) = o.url
@model struct DcvFooWithoutUrl
    name = CharField(max_length = 30, unique = true)
    Meta(table = "dcv_foowithouturl", app_label = "contenttypes_tests")
end
@model struct DcvFooWithUrl
    name = CharField(max_length = 30, unique = true)
    Meta(table = "dcv_foowithurl", app_label = "contenttypes_tests")
end
Juango.get_absolute_url(o::DcvFooWithUrl) = "/users/$(o.name)/"
@model struct DcvFooWithBrokenAbsoluteUrl
    name = CharField(max_length = 30, unique = true)
    Meta(table = "dcv_foowithbrokenabsoluteurl", app_label = "contenttypes_tests")
end
Juango.get_absolute_url(o::DcvFooWithBrokenAbsoluteUrl) = o.unknown_field
@model struct DcvModelWithNullFKToSite
    title = CharField(max_length = 200)
    site = ForeignKey(Site, null = true, on_delete = :CASCADE)
    Meta(table = "dcv_modelwithnullfktosite", app_label = "contenttypes_tests")
end
Juango.get_absolute_url(o::DcvModelWithNullFKToSite) = "/title/$(Juango.escape_uri_path(o.title))/"
@model struct DcvModelWithM2MToSite
    title = CharField(max_length = 200)
    sites = ManyToManyField(Site)
    Meta(table = "dcv_modelwithm2mtosite", app_label = "contenttypes_tests")
end
Juango.get_absolute_url(o::DcvModelWithM2MToSite) = "/title/$(Juango.escape_uri_path(o.title))/"
@model struct DcvUUIDModel
    id = UUIDField(primary_key = true, default = uuid4)
    Meta(table = "dcv_uuidmodel", app_label = "contenttypes_tests")
end
Juango.get_absolute_url(o::DcvUUIDModel) = "/uuid/$(o.pk)/"
redirect_stdout(devnull) do
    ms = [DcvAuthor, DcvArticle, DcvSchemeIncludedURL, DcvFooWithoutUrl, DcvFooWithUrl, DcvFooWithBrokenAbsoluteUrl, DcvUUIDModel]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
# (made once juango.sites is installed and migrated, in the shortcut view's tests)
const DCX_SITE_MODELS = [DcvModelWithNullFKToSite, DcvModelWithM2MToSite, through(DcvModelWithM2MToSite, :sites)]
dcx_req(host = "testserver") = Request("GET", "/"; headers = Dict("host" => host))
dcx_location(r) = getheader(r, "Location")

@testset "django contenttypes_tests: get_object_for_this_type (#533)" begin
    port_block() do
        a = create(DcvAuthor; name = "Boris")
        ct = get_for_model(DcvAuthor)
        # ContentTypesTests.test_get_object_for_this_type (and get_all_objects_for_this_type)
        @test get_object_for_this_type(ct; name = "Boris") == a
        @test get_object_for_this_type(ct; pk = a.pk).name == "Boris"
        @test_throws Juango.DoesNotExist get_object_for_this_type(ct; name = "Nobody")
        @test collect(get_all_objects_for_this_type(ct; name = "Boris")) == [a]
        @test isempty(get_all_objects_for_this_type(ct; name = "Nobody"))
        @test get_object_for_this_type(ct; db = "default", pk = a.pk) == a
        # a content type whose model is gone has no objects
        @test_throws Juango.DoesNotExist get_object_for_this_type(ContentType(app_label = "contenttypes_tests", model = "gone"); pk = 1)
    end
end

# (another file in this process may have left redirects pointing at a site; the redirects app isn't installed here,
#  so deleting the sites wouldn't cascade to them)
function dcx_clear_sites!()
    Juango.table_exists(Juango.backend(), "juango_redirect") && Juango.execute("DELETE FROM " * Juango.quote_name(Juango.backend(), "juango_redirect"))
    delete!(objects(Site)); clear_site_cache!()
end

@testset "django contenttypes_tests: test_views, the shortcut view (#533)" begin
    old_apps, old_urls = settings.INSTALLED_APPS, settings.ROOT_URLCONF
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.sites"]))
    redirect_stdout(() -> migrate(verbose = false), devnull)
    redirect_stdout(() -> Juango.sync_models!(DCX_SITE_MODELS), devnull)
    all(T -> T in PORT_MODELS, DCX_SITE_MODELS) || append!(PORT_MODELS, DCX_SITE_MODELS)
    configure!(ROOT_URLCONF = [path("shortcut/<content_type_id>/<path:object_id>/", contenttypes_shortcut)])
    try
        port_block() do
            dcx_clear_sites!()
            save!(Site(; id = settings.SITE_ID, domain = "testserver", name = "testserver"))
            c = Client()
            # ContentTypesViewsTests
            author = create(DcvAuthor; name = "Boris")
            for (t, d) in (("Old Article", DateTime(2001, 1, 1, 21, 22, 23)), ("Current Article", DateTime(2007, 9, 17, 21, 22, 23)))
                create(DcvArticle; title = t, slug = lowercase(replace(t, " " => "_")), author = author, date_created = d)
            end
            schemes = [create(DcvSchemeIncludedURL; url = u) for u in ("http://test_scheme_included_http/", "https://test_scheme_included_https/",
                                                                       "//test_default_scheme_kept/")]
            actid = get_for_model(DcvAuthor).id
            # test_shortcut_with_absolute_url
            r = get(c, "/shortcut/$actid/$(author.pk)/")
            @test r.status == 302 && dcx_location(r) == "http://testserver/authors/$(author.pk)/"
            # test_shortcut_with_absolute_url_including_scheme
            sct = get_for_model(DcvSchemeIncludedURL).id
            for s in schemes
                @test dcx_location(get(c, "/shortcut/$sct/$(s.pk)/")) == s.url
            end
            # test_shortcut_no_absolute_url
            for a in objects(DcvArticle)
                @test get(c, "/shortcut/$(get_for_model(DcvArticle).id)/$(a.pk)/").status == 404
            end
            @test get(c, "/shortcut/$actid/nobody/expects/").status == 404              # test_wrong_type_pk
            @test get(c, "/shortcut/$actid/42424242/").status == 404                    # test_shortcut_bad_pk
            @test get(c, "/shortcut/spam/$(author.pk)/").status == 404                  # test_nonint_content_type
            @test get(c, "/shortcut/42424242/$(author.pk)/").status == 404              # test_bad_content_type

            # ContentTypesViewsSiteRelTests
            dcx_clear_sites!()
            site1 = save!(Site(; id = settings.SITE_ID, domain = "example.com", name = "example.com"))
            site2 = create(Site; domain = "example2.com", name = "example2.com")
            site3 = create(Site; domain = "example3.com", name = "example3.com")
            # test_shortcut_view_with_null_site_fk
            obj = create(DcvModelWithNullFKToSite; title = "title")
            r = get(c, "/shortcut/$(get_for_model(DcvModelWithNullFKToSite).id)/$(obj.pk)/")
            @test dcx_location(r) == "http://example.com/title/title/"
            # (a ForeignKey to a site: that site's domain)
            obj2 = create(DcvModelWithNullFKToSite; title = "other", site = site3)
            @test dcx_location(get(c, "/shortcut/$(get_for_model(DcvModelWithNullFKToSite).id)/$(obj2.pk)/")) == "http://example3.com/title/other/"
            # test_shortcut_view_with_site_m2m
            mct = get_for_model(DcvModelWithM2MToSite).id
            site_3_obj = create(DcvModelWithM2MToSite; title = "Not Linked to Current Site")
            add!(site_3_obj.sites, site3)
            override_settings(SITE_ID = site2.id) do
                # the domain of the first site in the relation
                @test dcx_location(get(c, "/shortcut/$mct/$(site_3_obj.pk)/")) == "http://example3.com/title/Not%20Linked%20to%20Current%20Site/"
            end
            obj_with_sites = create(DcvModelWithM2MToSite; title = "Linked to Current Site")
            add!(obj_with_sites.sites, site1, site2, site3)
            want = "http://example2.com/title/Linked%20to%20Current%20Site/"
            override_settings(SITE_ID = site2.id) do
                # the current site's domain, when it's one of the object's sites
                @test dcx_location(get(c, "/shortcut/$mct/$(obj_with_sites.pk)/")) == want
            end
            override_settings(SITE_ID = nothing, ALLOWED_HOSTS = ["example2.com"]) do
                # the site matching the request's host
                @test dcx_location(get(c, "/shortcut/$mct/$(obj_with_sites.pk)/"; host = "example2.com")) == want
            end

            # ShortcutViewTests
            override_settings(ALLOWED_HOSTS = ["example.com", "Example.com"]) do
                req = dcx_req("Example.com")
                fct = get_for_model(DcvFooWithUrl)
                foo = create(DcvFooWithUrl; name = "john")
                # test_not_dependent_on_sites_app
                r = contenttypes_shortcut(req; content_type_id = fct.id, object_id = foo.id)
                @test dcx_location(r) == "http://example.com/users/john/"       # (the current site's domain)
                override_settings(INSTALLED_APPS = Juango.default_installed_apps()) do
                    r = contenttypes_shortcut(req; content_type_id = fct.id, object_id = foo.id)
                    @test dcx_location(r) == "http://Example.com/users/john/"
                end
                # test_model_without_get_absolute_url
                nourl = create(DcvFooWithoutUrl; name = "john")
                @test_throws Http404 contenttypes_shortcut(req; content_type_id = get_for_model(DcvFooWithoutUrl).id, object_id = nourl.id)
                # test_model_with_broken_get_absolute_url: its error isn't caught
                broken = create(DcvFooWithBrokenAbsoluteUrl; name = "john")
                e = try contenttypes_shortcut(req; content_type_id = get_for_model(DcvFooWithBrokenAbsoluteUrl).id, object_id = broken.id); nothing catch err; err end
                @test e !== nothing && !(e isa Http404)
                # test_invalid_uuid_pk_raises_404
                uct = get_for_model(DcvUUIDModel)
                bad = "1234-zzzz-5678-0000-invaliduuid"
                e = try contenttypes_shortcut(req; content_type_id = uct.id, object_id = bad); nothing catch err; err end
                @test e isa Http404 && occursin("Content type $(uct.id) object $bad doesn’t exist", sprint(showerror, e))
                u = create(DcvUUIDModel)
                @test dcx_location(contenttypes_shortcut(req; content_type_id = uct.id, object_id = string(u.pk))) == "http://example.com/uuid/$(u.pk)/"
            end
            dcx_clear_sites!()
        end
    finally
        configure!(INSTALLED_APPS = old_apps, ROOT_URLCONF = old_urls)
    end
end
