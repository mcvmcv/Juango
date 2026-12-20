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
