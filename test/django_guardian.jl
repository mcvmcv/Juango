# Object permissions (django-guardian, #112): after guardian's testapp tests (test_shortcuts.py: assign_perm,
# remove_perm, get_perms, get_users_with_perms, get_groups_with_perms, get_objects_for_user; test_core.py:
# ObjectPermissionChecker and its prefetching; test_backend; the get_obj_perms template tag; orphans).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct GrdProject
    name = CharField(max_length = 30)
    Meta(table = "grd_project", app_label = "grd", ordering = ["id"])
end
Base.show(io::IO, p::GrdProject) = print(io, p.name)
@model struct GrdCode                                   # (a key of its own, as text)
    code = CharField(max_length = 10, primary_key = true)
    Meta(table = "grd_code", app_label = "grd")
end
Base.show(io::IO, c::GrdCode) = print(io, c.code)
redirect_stdout(devnull) do
    ms = [GrdProject, GrdCode]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end

@testset "django-guardian: object permissions (#112)" begin
    old_apps, old_backends = settings.INSTALLED_APPS, get(settings, :AUTHENTICATION_BACKENDS, Any[ModelBackend()])
    @test_throws Juango.ImproperlyConfigured assign_perm("grd.change_grdproject", create_user("grd_early"), GrdProject(; name = "x"))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.guardian"]),
               AUTHENTICATION_BACKENDS = Any[ModelBackend(), ObjectPermissionBackend()])
    try
        migrate(verbose = false)
        @test isempty(Juango.makemigrations(app = "guardian", dry_run = true, verbose = false))     # (the migration matches the models, #469)
        joe, ann = create_user("grd_joe"), create_user("grd_ann")
        admins = create(Group; name = "grd_admins")
        add!(ann.groups, admins)
        p1, p2, p3 = (create(GrdProject; name = n) for n in ("Alpha", "Beta", "Gamma"))

        # assign_perm / get_perms / has_perm (the backend)
        row = assign_perm("change_grdproject", joe, p1)
        @test row isa UserObjectPermission && row.object_pk == string(p1.id) && Juango.obj_perm_object(row) == p1
        @test assign_perm("change_grdproject", joe, p1).id == row.id                          # (twice: the same row)
        @test get_perms(joe, p1) == ["change_grdproject"] && isempty(get_perms(joe, p2))
        @test has_perm(joe, "grd.change_grdproject"; obj = p1) && !has_perm(joe, "grd.change_grdproject"; obj = p2)
        @test has_perm(joe, "change_grdproject"; obj = p1)                                     # (a codename alone, with the object)
        @test !has_perm(joe, "grd.change_grdproject")                                          # (not model-wide)
        @test !has_perm(joe, "auth.change_grdproject"; obj = p1)                               # (another app's)
        @test "grd.change_grdproject" in get_all_permissions(joe; obj = p1) && isempty(get_all_permissions(joe; obj = p2))
        # groups
        assign_perm("grd.view_grdproject", admins, p2)
        @test get_perms(admins, p2) == ["view_grdproject"] && get_perms(ann, p2) == ["view_grdproject"]
        @test get_group_perms(ann, p2) == ["view_grdproject"] && isempty(get_user_perms(ann, p2))
        @test has_perm(ann, "grd.view_grdproject"; obj = p2) && "grd.view_grdproject" in get_group_permissions(ann; obj = p2)
        assign_perm(Juango.get(Permission; codename = "delete_grdproject"), ann, p2)          # (a Permission)
        @test get_perms(ann, p2) == ["delete_grdproject", "view_grdproject"] && get_user_perms(ann, p2) == ["delete_grdproject"]
        # bulk: a queryset or a list
        rows = assign_perm("grd.add_grdproject", joe, filter(GrdProject; name__in = ["Beta", "Gamma"]))
        @test length(rows) == 2 && "add_grdproject" in get_perms(joe, p3) && isempty(assign_perm("add_grdproject", joe, GrdProject[]))
        # errors: an unknown codename, another model's permission, neither a user nor a group, no app label without an object
        @test_throws DoesNotExist assign_perm("fly_grdproject", joe, p1)
        @test_throws ArgumentError assign_perm("auth.change_user", joe, p1)
        @test_throws ArgumentError assign_perm("change_grdproject", "joe", p1)
        @test_throws ArgumentError assign_perm("change_grdproject", joe)
        # superusers have everything; inactive users nothing
        boss = create_superuser("grd_boss"; password = "x-y-z-123")
        @test get_perms(boss, p3) == ["add_grdproject", "change_grdproject", "delete_grdproject", "view_grdproject"]
        sleepy = create_user("grd_sleepy"); assign_perm("view_grdproject", sleepy, p1)
        sleepy.is_active = false; save!(sleepy)
        @test isempty(get_perms(sleepy, p1)) && !has_perm(sleepy, "grd.view_grdproject"; obj = p1)

        # get_objects_for_user
        @test collect(get_objects_for_user(joe, "grd.change_grdproject")) == [p1]
        @test Set(get_objects_for_user(joe, ["grd.change_grdproject", "grd.add_grdproject"]; any_perm = true)) == Set([p1, p2, p3])
        @test isempty(get_objects_for_user(joe, ["grd.change_grdproject", "grd.add_grdproject"]))      # (all of them: none has both)
        assign_perm("add_grdproject", joe, p1)
        @test collect(get_objects_for_user(joe, ["grd.change_grdproject", "grd.add_grdproject"])) == [p1]
        @test collect(get_objects_for_user(ann, "view_grdproject"; klass = GrdProject)) == [p2]
        @test isempty(get_objects_for_user(ann, "view_grdproject"; klass = GrdProject, use_groups = false))
        @test collect(get_objects_for_user(ann, "grd.view_grdproject"; klass = filter(GrdProject; name = "Alpha"))) == GrdProject[]
        @test count(get_objects_for_user(boss, "grd.view_grdproject")) == 3
        @test count(get_objects_for_user(boss, "grd.view_grdproject"; with_superuser = false)) == 3          # (model-wide: a superuser has them all)
        @test isempty(get_objects_for_user(boss, "grd.view_grdproject"; with_superuser = false, accept_global_perms = false))
        @test isempty(get_objects_for_user(sleepy, "grd.view_grdproject")) && isempty(get_objects_for_user(AnonymousUser(), "grd.view_grdproject"))
        # a model-wide permission counts for every object, unless accept_global_perms = false
        assign_perm("grd.view_grdproject", joe)
        joe = Juango.get(User; id = joe.id)
        @test has_perm(joe, "grd.view_grdproject") && count(get_objects_for_user(joe, "grd.view_grdproject")) == 3
        @test isempty(get_objects_for_user(joe, "grd.view_grdproject"; accept_global_perms = false))
        @test get_perms(joe, p3) == ["add_grdproject"]                                        # (get_perms: the object's own only)
        remove_perm("grd.view_grdproject", joe)
        joe = Juango.get(User; id = joe.id)
        @test !has_perm(joe, "grd.view_grdproject")
        @test_throws ArgumentError get_objects_for_user(joe, "change_grdproject")               # (no app label, no klass)
        @test_throws ArgumentError get_objects_for_user(joe, ["grd.change_grdproject", "auth.change_user"])

        # get_users_with_perms / get_groups_with_perms
        @test Set(u.username for u in get_users_with_perms(p2)) == Set(["grd_ann", "grd_joe"])
        @test Set(u.username for u in get_users_with_perms(p2; with_group_users = false)) == Set(["grd_ann", "grd_joe"])
        d = get_users_with_perms(p2; attach_perms = true)
        @test Dict(u.username => ps for (u, ps) in d) == Dict("grd_ann" => ["delete_grdproject", "view_grdproject"], "grd_joe" => ["add_grdproject"])
        @test Set(u.username for u in get_users_with_perms(p2; only_with_perms_in = ["view_grdproject"])) == Set(["grd_ann"])
        @test "grd_boss" in [u.username for u in get_users_with_perms(p2; with_superusers = true)]
        @test collect(get_groups_with_perms(p2)) == [admins] && isempty(get_groups_with_perms(p1))
        @test Dict(g.name => ps for (g, ps) in get_groups_with_perms(p2; attach_perms = true)) == Dict("grd_admins" => ["view_grdproject"])

        # remove_perm
        remove_perm("change_grdproject", joe, p1)
        @test get_perms(joe, p1) == ["add_grdproject"]
        remove_perm("grd.add_grdproject", joe, GrdProject[p1, p2])
        @test isempty(get_perms(joe, p1)) && isempty(get_perms(joe, p2)) && get_perms(joe, p3) == ["add_grdproject"]
        remove_perm("view_grdproject", admins, p2)
        @test get_perms(ann, p2) == ["delete_grdproject"]

        # ObjectPermissionChecker: remembers, and prefetches a list in a query or two
        assign_perm("change_grdproject", ann, p1); assign_perm("view_grdproject", admins, p3)
        ck = ObjectPermissionChecker(ann)
        @test has_perm(ck, "change_grdproject", p1) && has_perm(ck, "grd.change_grdproject", p1) && !has_perm(ck, "auth.change_grdproject", p1)
        @test last(count_queries(() -> has_perm(ck, "change_grdproject", p1))) == 0
        ck2 = ObjectPermissionChecker(ann)
        prefetch_perms!(ck2, objects(GrdProject))
        _, n = count_queries() do
            @test get_perms(ck2, p1) == ["change_grdproject"] && get_perms(ck2, p2) == ["delete_grdproject"] && get_perms(ck2, p3) == ["view_grdproject"]
        end
        @test n == 0
        @test last(count_queries(() -> prefetch_perms!(ObjectPermissionChecker(ann), objects(GrdProject)))) <= 4
        @test get_perms(prefetch_perms!(ObjectPermissionChecker(boss), [p1]), p1) |> length == 4
        @test isempty(get_perms(prefetch_perms!(ObjectPermissionChecker(sleepy), [p1]), p1))
        @test get_perms(prefetch_perms!(ObjectPermissionChecker(admins), [p1, p3]), p3) == ["view_grdproject"]

        # a model with a key of its own (text)
        c1 = create(GrdCode; code = "AB-1")
        assign_perm("change_grdcode", joe, c1)
        @test get_perms(joe, c1) == ["change_grdcode"] && collect(get_objects_for_user(joe, "grd.change_grdcode")) == [c1]

        # the template tag
        t = Template("{% load guardian_tags %}{% get_obj_perms user for p as \"pp\" %}{% if \"change_grdproject\" in pp %}can{% else %}can't{% endif %} {{ pp|join:\",\" }}")
        @test render(t, Dict("user" => ann, "p" => p1)) == "can change_grdproject"
        @test render(t, Dict("user" => joe, "p" => p1)) == "can't "
        @test render(t, Dict("user" => AnonymousUser(), "p" => p1)) == "can't "
        @test_throws TemplateSyntaxError Template("{% load guardian_tags %}{% get_obj_perms user p as pp %}")

        # orphans: rows for deleted objects stay until clean_orphan_obj_perms
        doomed = create(GrdProject; name = "Doomed")
        assign_perm("view_grdproject", joe, doomed); assign_perm("view_grdproject", admins, doomed)
        doomed_id = doomed.id
        delete!(doomed)
        @test count(filter(UserObjectPermission; object_pk = string(doomed_id), content_type = get_for_model(GrdProject))) == 1
        io = IOBuffer(); call_command("clean_orphan_obj_perms"; stdout = io)
        @test occursin("Removed 2 object permission entries", String(take!(io)))
        @test clean_orphan_obj_perms() == 0 && !isempty(get_perms(ann, p1))
        @test occursin("(deleted)", Juango.obj_perm_repr(UserObjectPermission(; user = joe, permission = Juango.get(Permission; codename = "view_grdproject"),
                                                                                 content_type = get_for_model(GrdProject), object_pk = "999999")))
        # the admin lists the rows
        @test Admin.is_registered(UserObjectPermission) && Admin.is_registered(GroupObjectPermission)
        # deleting a user or a group deletes their rows
        delete!(Juango.get(Group; id = admins.id))
        @test !exists(filter(GroupObjectPermission; group_id = admins.id))
    finally
        delete!(objects(UserObjectPermission)); delete!(objects(GroupObjectPermission))
        configure!(INSTALLED_APPS = old_apps, AUTHENTICATION_BACKENDS = old_backends)
    end
end
