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
@model struct GrdPost                                   # (owned by a user and a group, for GuardedModelAdmin)
    title = CharField(max_length = 30)
    owner = ForeignKey(USER_MODEL; on_delete = :CASCADE, null = true, blank = true)
    team = ForeignKey(Group; on_delete = :SET_NULL, null = true, blank = true)
    Meta(table = "grd_post", app_label = "grd", ordering = ["id"])
end
Base.show(io::IO, p::GrdPost) = print(io, p.title)
@model struct GrdMixed                                  # (its permissions in direct foreign key models)
    name = CharField(max_length = 30)
    Meta(table = "grd_mixed", app_label = "grd", ordering = ["id"])
end
Base.show(io::IO, p::GrdMixed) = print(io, p.name)
@model struct GrdMixedUserPerm
    permission = ForeignKey(Permission; on_delete = :CASCADE)
    user = ForeignKey(USER_MODEL; on_delete = :CASCADE)
    content_object = ForeignKey(GrdMixed; on_delete = :CASCADE)
    Meta(table = "grd_mixed_userperm", app_label = "grd", unique_together = [(:user, :permission, :content_object)])
end
@model struct GrdMixedGroupPerm
    permission = ForeignKey(Permission; on_delete = :CASCADE)
    group = ForeignKey(Group; on_delete = :CASCADE)
    content_object = ForeignKey(GrdMixed; on_delete = :CASCADE)
    Meta(table = "grd_mixed_groupperm", app_label = "grd", unique_together = [(:group, :permission, :content_object)])
end
redirect_stdout(devnull) do
    ms = [GrdProject, GrdCode, GrdPost, GrdMixed, GrdMixedUserPerm, GrdMixedGroupPerm]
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
        delete!(filter(User; username = "AnonymousUser"))
        configure!(INSTALLED_APPS = old_apps, AUTHENTICATION_BACKENDS = old_backends)
    end
end

# #565: after guardian's test_shortcuts (get_objects_for_group, get_perms_for_model, get_identity, the anonymous
# user), test_decorators (permission_required with lookups, return_403/404, the GUARDIAN_RENDER/RAISE settings),
# test_mixins (PermissionListMixin), test_forms, test_direct_rel (direct foreign key models), test_admin
# (GuardedModelAdmin: the permissions pages, owned/permitted objects only, the reinforced checks) and
# GUARDIAN_AUTO_PREFETCH.
grd_titles(r) = Set(m.match for m in eachmatch(r"P-(one|two|three)", text(r)))
grd_view(req; kw...) = HttpResponse("ok " * join([string(v) for (_, v) in kw], ","))
@testset "django-guardian: anonymous user, groups, decorators, forms, direct models, GuardedModelAdmin (#565)" begin
    old = Dict(k => get(settings, k, nothing) for k in (:INSTALLED_APPS, :AUTHENTICATION_BACKENDS, :ROOT_URLCONF, :ANONYMOUS_USER_NAME,
                                                         :GUARDIAN_RENDER_403, :GUARDIAN_RAISE_403, :GUARDIAN_RENDER_404, :GUARDIAN_RAISE_404,
                                                         :GUARDIAN_TEMPLATE_403, :GUARDIAN_AUTO_PREFETCH))
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.guardian"]),
               AUTHENTICATION_BACKENDS = Any[ModelBackend(), ObjectPermissionBackend()])
    grdsite = Admin.AdminSite("grdadmin")
    try
        migrate(verbose = false)
        p1, p2, p3 = (create(GrdPost; title = t) for t in ("P-one", "P-two", "P-three"))

        # the anonymous user: migrate creates it; an AnonymousUser has its object permissions
        anon = get_anonymous_user()
        @test anon.username == "AnonymousUser" && !Juango.has_usable_password(anon)
        assign_perm("view_grdpost", AnonymousUser(), p1)
        @test get_perms(AnonymousUser(), p1) == ["view_grdpost"] && get_perms(anon, p1) == ["view_grdpost"]
        @test has_perm(AnonymousUser(), "grd.view_grdpost"; obj = p1) && !has_perm(AnonymousUser(), "grd.view_grdpost"; obj = p2)
        @test collect(get_objects_for_user(AnonymousUser(), "grd.view_grdpost")) == [p1]
        @test has_perm(ObjectPermissionChecker(AnonymousUser()), "view_grdpost", p1)
        @test get_identity(AnonymousUser())[1] == anon
        @test render(Template("{% load guardian_tags %}{% get_obj_perms user for p as \"pp\" %}{{ pp|join:\",\" }}"),
                     Dict("user" => AnonymousUser(), "p" => p1)) == "view_grdpost"
        configure!(ANONYMOUS_USER_NAME = nothing)               # (off: anonymous visitors have nothing)
        @test isempty(get_perms(AnonymousUser(), p1)) && !has_perm(AnonymousUser(), "grd.view_grdpost"; obj = p1)
        @test isempty(get_objects_for_user(AnonymousUser(), "grd.view_grdpost"))
        @test_throws Juango.ImproperlyConfigured get_anonymous_user()
        @test_throws ArgumentError assign_perm("view_grdpost", AnonymousUser(), p2)
        configure!(ANONYMOUS_USER_NAME = "AnonymousUser")

        # get_identity, get_perms_for_model
        joe = create_user("grd2_joe"; password = "pw-joe"); grp = create(Group; name = "grd2_team")
        @test get_identity(joe) == (joe, nothing) && get_identity(grp) == (nothing, grp)
        @test get_identity(objects(User))[2] === nothing && get_identity(objects(Group))[1] === nothing
        @test get_identity([grp]) == (nothing, [grp]) && get_identity(Any[]) == (nothing, nothing)
        @test_throws ArgumentError get_identity(1)
        codes = ["add_grdpost", "change_grdpost", "delete_grdpost", "view_grdpost"]
        @test sort([p.codename for p in get_perms_for_model(GrdPost)]) == codes
        @test sort([p.codename for p in get_perms_for_model(p1)]) == codes == sort([p.codename for p in get_perms_for_model("grd.GrdPost")])

        # get_objects_for_group
        assign_perm("change_grdpost", grp, p2); assign_perm("view_grdpost", grp, p2); assign_perm("view_grdpost", grp, p3)
        @test Set(get_objects_for_group(grp, "grd.view_grdpost")) == Set([p2, p3])
        @test collect(get_objects_for_group(grp, ["grd.change_grdpost", "grd.view_grdpost"])) == [p2]
        @test Set(get_objects_for_group(grp, ["change_grdpost", "view_grdpost"]; klass = GrdPost, any_perm = true)) == Set([p2, p3])
        @test isempty(get_objects_for_group(grp, "grd.delete_grdpost"))
        add!(grp.permissions, Juango.get(Permission; codename = "delete_grdpost"))      # (model-wide: every object)
        @test count(get_objects_for_group(grp, "grd.delete_grdpost")) == 3
        @test isempty(get_objects_for_group(grp, "grd.delete_grdpost"; accept_global_perms = false))
        @test_throws ArgumentError get_objects_for_group(grp, "change_grdpost")

        # direct foreign key models hold GrdMixed's permissions
        m1, m2 = create(GrdMixed; name = "M1"), create(GrdMixed; name = "M2")
        @test get_user_obj_perms_model(m1) === GrdMixedUserPerm && get_group_obj_perms_model(GrdMixed) === GrdMixedGroupPerm
        @test get_user_obj_perms_model(p1) === UserObjectPermission
        r = assign_perm("change_grdmixed", joe, m1)
        @test r isa GrdMixedUserPerm && r.content_object_id == m1.id && !exists(filter(UserObjectPermission; user = joe))
        assign_perm("view_grdmixed", grp, m2); add!(joe.groups, grp)
        @test get_perms(joe, m1) == ["change_grdmixed"] && get_perms(joe, m2) == ["view_grdmixed"] && get_group_perms(grp, m2) == ["view_grdmixed"]
        @test has_perm(joe, "grd.change_grdmixed"; obj = m1) && !has_perm(joe, "grd.change_grdmixed"; obj = m2)
        @test collect(get_objects_for_user(joe, "grd.change_grdmixed")) == [m1]
        @test Set(get_objects_for_user(joe, ["grd.change_grdmixed", "grd.view_grdmixed"]; any_perm = true)) == Set([m1, m2])
        @test collect(get_objects_for_group(grp, "grd.view_grdmixed")) == [m2]
        @test [u.username for u in get_users_with_perms(m1)] == ["grd2_joe"] && collect(get_groups_with_perms(m2)) == [grp]
        ck = prefetch_perms!(ObjectPermissionChecker(joe), [m1, m2])
        @test last(count_queries(() -> get_perms(ck, m2))) == 0 && get_perms(ck, m2) == ["view_grdmixed"]
        remove_perm("change_grdmixed", joe, m1)
        @test isempty(get_perms(joe, m1)) && !exists(objects(GrdMixedUserPerm))
        assign_perm("change_grdmixed", joe, m1)
        delete!(m1)                                                         # (a real foreign key: its rows go with it)
        @test !exists(objects(GrdMixedUserPerm))

        # GUARDIAN_AUTO_PREFETCH: a user's object permissions are read once
        configure!(GUARDIAN_AUTO_PREFETCH = true)
        joe = Juango.get(User; id = joe.id)
        @test get_perms(joe, p2) == ["change_grdpost", "view_grdpost"]
        _, n = count_queries() do
            @test get_perms(joe, p3) == ["view_grdpost"] && isempty(get_perms(joe, p1)) && get_perms(joe, m2) == ["view_grdmixed"]
        end
        @test n == 0
        assign_perm("add_grdpost", joe, p1)                                 # (assigning forgets what was read)
        @test get_perms(joe, p1) == ["add_grdpost"]
        remove_perm("add_grdpost", joe, p1)
        configure!(GUARDIAN_AUTO_PREFETCH = old[:GUARDIAN_AUTO_PREFETCH])

        # forms
        ann = create_user("grd2_ann"; password = "pw-ann", is_staff = true)
        f = UserObjectPermissionsForm(ann, p1)
        @test sort(first.(f.fields[1].choices)) == codes && occursin("name=\"permissions\"", string(Juango.as_div(f)))
        f = UserObjectPermissionsForm(ann, p1; data = Dict("permissions" => ["change_grdpost", "view_grdpost"]))
        @test is_valid(f); save_obj_perms!(f)
        @test get_user_perms(ann, p1) == ["change_grdpost", "view_grdpost"]
        f = UserObjectPermissionsForm(ann, p1; data = Dict("permissions" => ["view_grdpost"]))
        @test f.initial[:permissions] == ["change_grdpost", "view_grdpost"]
        @test is_valid(f); save_obj_perms!(f)
        @test get_user_perms(ann, p1) == ["view_grdpost"]
        @test !is_valid(UserObjectPermissionsForm(ann, p1; data = Dict("permissions" => ["fly_grdpost"])))
        @test !is_valid(UserObjectPermissionsForm(ann, p1; data = Dict{String,Any}(), required = true))
        g = GroupObjectPermissionsForm(grp, p3; data = Dict("permissions" => ["change_grdpost"]))
        @test is_valid(g); save_obj_perms!(g)
        @test get_group_perms(grp, p3) == ["change_grdpost"]
        @test_throws ArgumentError save_obj_perms!(Form([:x => CharField()]; data = Dict("x" => "1")))

        # decorators and PermissionListMixin
        lv = ListView(GrdPost; template = "grd_list.html", PermissionListMixin("grd.view_grdpost")...)
        write(joinpath(TPL, "grd_list.html"), "{% for p in object_list %}{{ p }};{% endfor %}")
        GuardedModelAdmin(GrdPost; site = grdsite)                         # (before the URLs: they're the admin's)
        GuardedModelAdmin(GrdMixed; site = grdsite, reinforced = true)
        configure!(ROOT_URLCONF = vcat(old[:ROOT_URLCONF], [
            path("grd/redirect/<str:title>/", guardian_permission_required("grd.change_grdpost", (GrdPost, "title", "title"))(grd_view)),
            path("grd/403/<str:title>/", permission_required_or_403("grd.change_grdpost", (GrdPost, "title", "title"))(grd_view)),
            path("grd/404/<str:title>/", permission_required_or_404("grd.change_grdpost", ("grd.GrdPost", "title", "title"))(grd_view)),
            path("grd/tuple/<str:title>/", permission_required("grd.change_grdpost", (filter(GrdPost; title__startswith = "P-"), "title", "title"))(grd_view)),
            path("grd/global/<str:title>/", permission_required_or_403("grd.change_grdpost", (GrdPost, "title", "title"); accept_global_perms = true)(grd_view)),
            path("grd/bad/<str:title>/", permission_required_or_403("grd.change_grdpost", (GrdPost, "title", "name"))(grd_view)),
            path("grd/list/", lv),
            path("grdadmin/", Admin.urls(grdsite))]))
        c = Client(); force_login!(c, Juango.get(User; id = joe.id))
        @test text(get(c, "/grd/403/P-two/")) == "ok P-two"                             # (the group's change_grdpost for P-two)
        @test get(c, "/grd/403/P-one/").status == 403 && get(c, "/grd/404/P-one/").status == 404
        @test get(c, "/grd/404/P-nope/").status == 404 && text(get(c, "/grd/404/P-two/")) == "ok P-two"
        r = get(c, "/grd/redirect/P-one/")
        @test r.status == 302 && occursin("next=/grd/redirect/P-one/", getheader(r, "Location"))
        @test text(get(c, "/grd/tuple/P-two/")) == "ok P-two" && get(c, "/grd/tuple/P-one/").status == 302
        @test get(c, "/grd/global/P-one/").status == 403
        add!(joe.user_permissions, Juango.get(Permission; codename = "change_grdpost"))
        @test get(c, "/grd/global/P-one/").status == 200 && get(c, "/grd/403/P-one/").status == 403    # (the object's permission only, without accept_global_perms)
        remove!(joe.user_permissions, Juango.get(Permission; codename = "change_grdpost"))
        @test get(c, "/grd/bad/P-one/").status == 500                                  # (ArgumentError: no such view argument)
        @test_throws ArgumentError guardian_permission_required(:change)
        configure!(GUARDIAN_RAISE_403 = true)
        @test get(c, "/grd/403/P-one/").status == 403                                  # (PermissionDenied, the 403 handler's page)
        configure!(GUARDIAN_RENDER_403 = true)
        @test get(c, "/grd/403/P-one/").status == 500                                  # (ImproperlyConfigured: both)
        configure!(GUARDIAN_RAISE_403 = false, GUARDIAN_TEMPLATE_403 = "grd_403.html")
        write(joinpath(TPL, "grd_403.html"), "no way")
        r = get(c, "/grd/403/P-one/")
        @test r.status == 403 && text(r) == "no way"
        configure!(GUARDIAN_RENDER_403 = false, GUARDIAN_RAISE_404 = true)
        @test get(c, "/grd/404/P-one/").status == 404
        configure!(GUARDIAN_RAISE_404 = false)
        @test text(get(c, "/grd/list/")) == "P-two;"                                     # (the group's view_grdpost; P-three's went with the form above)
        @test text(get(Client(), "/grd/list/")) == "P-one;"                              # (the anonymous user's)

        # GuardedModelAdmin: the object permissions pages
        root = create_superuser("grd2_root"; password = "pw-root")
        rc = Client(); force_login!(rc, Juango.get(User; id = root.id))
        r = get(rc, "/grdadmin/grd/grdpost/$(p1.id)/change/")
        @test r.status == 200 && occursin("href=\"../permissions/\"", text(r)) && occursin("Object permissions", text(r))
        purl = "/grdadmin/grd/grdpost/$(p1.id)/permissions/"
        r = get(rc, purl)
        @test r.status == 200 && occursin("grd2_ann", text(r)) && occursin("AnonymousUser", text(r)) && occursin("name=\"submit_manage_user\"", text(r))
        @test get(rc, "/grdadmin/grd/grdpost/99999/permissions/").status == 404
        r = post(rc, purl, Dict("user" => "grd2_joe", "submit_manage_user" => "1"))
        @test r.status == 302 && getheader(r, "Location") == "$(purl)user-manage/$(joe.id)/"
        r = post(rc, purl, Dict("user" => "nobody", "submit_manage_user" => "1"))
        @test r.status == 200 && occursin("This user does not exist", text(r))
        r = post(rc, purl, Dict("group" => "grd2_team", "submit_manage_group" => "1"))
        @test r.status == 302 && getheader(r, "Location") == "$(purl)group-manage/$(grp.id)/"
        @test occursin("This group does not exist", text(post(rc, purl, Dict("group" => "nope", "submit_manage_group" => "1"))))
        uurl = "$(purl)user-manage/$(joe.id)/"
        r = get(rc, uurl)
        @test r.status == 200 && occursin("type=\"checkbox\"", text(r)) && occursin("value=\"change_grdpost\"", text(r))
        r = post(rc, uurl, Dict("permissions" => ["change_grdpost", "delete_grdpost"]))
        @test r.status == 302 && getheader(r, "Location") == uurl
        @test get_user_perms(joe, p1) == ["change_grdpost", "delete_grdpost"]
        @test get(rc, "$(purl)user-manage/99999/").status == 404
        gurl = "$(purl)group-manage/$(grp.id)/"
        @test post(rc, gurl, Dict("permissions" => ["view_grdpost"])).status == 302 && get_group_perms(grp, p1) == ["view_grdpost"]
        # staff with only the model's change permission may use them; without it, back to the index
        sc = Client(); force_login!(sc, Juango.get(User; id = ann.id))
        @test getheader(get(sc, purl), "Location") == "/grdadmin/"
        add!(ann.user_permissions, Juango.get(Permission; codename = "change_grdpost"))
        @test get(sc, purl).status == 200 && get(sc, uurl).status == 200
        # reinforced: the guardian permissions too
        murl = "/grdadmin/grd/grdmixed/$(m2.id)/permissions/"
        add!(ann.user_permissions, Juango.get(Permission; codename = "change_grdmixed"))
        @test getheader(get(sc, murl), "Location") == "/grdadmin/"
        add!(ann.user_permissions, Juango.get(Permission; codename = "view_userobjectpermission"))
        @test getheader(get(sc, murl), "Location") == "/grdadmin/"
        add!(ann.user_permissions, Juango.get(Permission; codename = "view_groupobjectpermission"))
        @test get(sc, murl).status == 200 && occursin("grd2_team", text(get(sc, murl)))
        @test getheader(get(sc, "$(murl)user-manage/$(joe.id)/"), "Location") == "/grdadmin/"
        add!(ann.user_permissions, Juango.get(Permission; codename = "change_userobjectpermission"))
        @test get(sc, "$(murl)user-manage/$(joe.id)/").status == 200

        # owned / permitted objects only
        p1.owner = ann; save!(p1); p2.team = grp; save!(p2)
        GuardedModelAdmin(GrdPost; site = grdsite, user_can_access_owned_objects_only = true, user_owned_objects_field = :owner)
        r = get(sc, "/grdadmin/grd/grdpost/")
        @test occursin("P-one", text(r)) && !occursin("P-two", text(r)) && !occursin("P-three", text(r))
        @test get(sc, "/grdadmin/grd/grdpost/$(p2.id)/permissions/").status == 404
        @test occursin("P-three", text(get(rc, "/grdadmin/grd/grdpost/")))                  # (not for superusers)
        add!(ann.groups, grp)
        GuardedModelAdmin(GrdPost; site = grdsite, user_can_access_owned_by_group_objects_only = true, group_owned_objects_field = :team)
        r = get(sc, "/grdadmin/grd/grdpost/")
        @test grd_titles(r) == Set(["P-two"])
        GuardedModelAdmin(GrdPost; site = grdsite, user_can_access_permitted_objects_only = true, permitted_objects_perms = ["grd.view_grdpost"])
        r = get(sc, "/grdadmin/grd/grdpost/")                                           # (ann's view_grdpost for P-one; her group's for P-one and P-two)
        @test occursin("P-one", text(r)) && occursin("P-two", text(r)) && !occursin("P-three", text(r))
        # check_object_permissions: an object's permissions count in the admin's checks
        bob = create_user("grd2_bob"; password = "pw-bob", is_staff = true)
        bc = Client(); force_login!(bc, Juango.get(User; id = bob.id))
        GuardedModelAdmin(GrdPost; site = grdsite)
        assign_perm("change_grdpost", bob, p3)
        @test get(bc, "/grdadmin/grd/grdpost/").status == 403
        GuardedModelAdmin(GrdPost; site = grdsite, check_object_permissions = true, user_can_access_permitted_objects_only = true,
                          permitted_objects_perms = ["grd.change_grdpost"])
        r = get(bc, "/grdadmin/grd/grdpost/")
        @test r.status == 200 && occursin("P-three", text(r)) && !occursin("P-one", text(r))
        @test get(bc, "/grdadmin/grd/grdpost/$(p3.id)/change/").status == 200
        @test get(bc, "/grdadmin/grd/grdpost/$(p3.id)/delete/").status == 403
    finally
        delete!(objects(UserObjectPermission)); delete!(objects(GroupObjectPermission))
        delete!(filter(User; username = "AnonymousUser"))
        configure!(; (k => v for (k, v) in old if k !== :ANONYMOUS_USER_NAME)...)
        configure!(ANONYMOUS_USER_NAME = "AnonymousUser")
    end
end

# GuardedInlineAdminMixin (#590): guardian's test_admin.py GuardedInlineAdminMixinTests
@testset "django-guardian: GuardedInlineAdminMixin (#590)" begin
    old_apps, old_backends = settings.INSTALLED_APPS, get(settings, :AUTHENTICATION_BACKENDS, Any[ModelBackend()])
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.guardian"]),
               AUTHENTICATION_BACKENDS = Any[ModelBackend(), ObjectPermissionBackend()])
    try
        migrate(verbose = false)
        user = create_user("grdi_user"; password = "pw")
        other = create_user("grdi_other"; password = "pw")
        root = create_superuser("grdi_root"; password = "pw")
        post = create(GrdPost; title = "Inline", owner = user)
        inline = GuardedInlineAdminMixin(Admin.StackedInline(GrdPost; extra = 0))
        @test inline isa Admin.InlineAdmin && inline.style === :stacked && inline.extra == 0
        rq(u) = (r = Request("GET", "/"); r.user = Juango.get(User; id = u.id); r)
        can(u, action, obj = nothing) = Admin.inline_can(rq(u), inline, action, obj)
        for action in (:add, :change, :view, :delete)          # test_inline_has_<action>_permission_with_object_permission
            @test !can(user, action, post)
            assign_perm("$(action)_grdpost", user, post)
            @test can(user, action, post)
            @test !can(other, action, post)                    # test_inline_permission_denied_for_other_user
        end
        for action in (:add, :change, :view, :delete)          # test_inline_with_none_object (an object permission isn't global)
            @test !can(user, action)
        end
        add!(Juango.get(User; id = user.id).user_permissions, Juango.get(Permission; codename = "add_grdpost"))
        @test can(user, :add)                                  # test_inline_has_add_permission_global
        @test all(a -> can(root, a, post) && can(root, a), (:add, :change, :view, :delete))   # test_superuser_has_all_inline_permissions
        tab = GuardedInlineAdminMixin(Admin.TabularInline(GrdPost; has_delete_permission = (req, obj) -> false))
        @test tab.style === :tabular                           # test_inline_with_tabular_admin (and a check of its own stays)
        @test Admin.inline_can(rq(root), tab, :view, post) && !Admin.inline_can(rq(root), tab, :delete, post)
    finally
        delete!(objects(UserObjectPermission)); delete!(objects(GroupObjectPermission))
        delete!(filter(User; username = "AnonymousUser"))
        configure!(INSTALLED_APPS = old_apps, AUTHENTICATION_BACKENDS = old_backends)
    end
end
