# Permission policies (src/admin/policies.jl), with Wagtail's own tests ported: wagtail/tests/permission_policies/
# test_permission_policies.py (Blanket, AuthenticationOnly, Model and Ownership policies, on images) and
# test_collection_permission_policies.py (the collection policies; Wagtail tests them on documents, here on images,
# which have a collection and an owner too, with add_image, change_image and choose_image).
# julia --project=test lib/JuangoCMS/test/cms_policies.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

"The ids of a queryset's (or a list's) objects, to compare as sets (Wagtail's assertResultSetEqual)."
pp_ids(qs) = Set(x.id for x in qs)
"The ids of this file's users in a queryset of users (the user table may hold other test files' users)."
pp_users(qs) = pp_ids(filter(qs; username__startswith = "pp-"))
pp_name(u) = Juango.is_authenticated(u) ? u.username : "anonymous"
pp_perm(model, code) = get(objects(Juango.Permission); content_type = get_for_model(model), codename = code)
"Wagtail's get_test_image_file (a small white PNG: the policies don't look at it)."
pp_image_file() = UploadedFile("test.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(8, 8, (255, 255, 255, 255)));
                               content_type = "image/png")
"A group (named \"cmstest ...\": cms_block deletes those) with these model permissions."
function pp_group(name, perms = ())
    g = create(Juango.Group; name = "cmstest " * name)
    for p in perms
        Juango.add!(g.permissions, p)
    end
    g
end
"Wagtail's create_user / create_superuser (\"pp-<name>\"), in these groups, with these permissions."
function pp_user(name; superuser::Bool = false, active::Bool = true, groups = (), perms = ())
    u = superuser ? Juango.create_superuser("pp-" * name, name * "@example.com") : Juango.create_user("pp-" * name, name * "@example.com")
    for g in groups
        Juango.add!(u.groups, g)
    end
    for p in perms
        Juango.add!(u.user_permissions, p)
    end
    if !active
        u.is_active = false
        save!(u)
    end
    u
end
"A block of Wagtail's TestCase without a fixture: the cms app installed, and the users made here deleted after."
pp_block(f) = cms_block(; fixture = false) do
    try
        f()
    finally
        delete!(filter(objects(Juango.User); username__startswith = "pp-"))
    end
end

"""
Wagtail's assertUserPermissionMatrix: `cases` are `(user, expected...)`, one expected result per action. A
`(username, action)` in `broken` is a known disagreement with Wagtail (`@test_broken`).
"""
function pp_matrix(p, cases, actions = ("add", "change", "delete", "frobnicate"); broken = ())
    for c in cases
        u = c[1]
        for (a, e) in zip(actions, c[2:end])
            got = user_has_permission(p, u, a)
            if (pp_name(u), a) in broken
                @test_broken (pp_name(u), a, got) == (pp_name(u), a, e)
            else
                @test (pp_name(u), a, got) == (pp_name(u), a, e)
            end
        end
    end
end
"Wagtail's assertUserInstancePermissionMatrix, on `instance`: `(user, expected...)` per action."
function pp_instance_matrix(p, instance, cases, actions = ("change", "delete", "frobnicate"); broken = ())
    for c in cases
        u = c[1]
        for (a, e) in zip(actions, c[2:end])
            got = user_has_permission_for_instance(p, u, a, instance)
            if (pp_name(u), a) in broken
                @test_broken (pp_name(u), a, instance.id, got) == (pp_name(u), a, instance.id, e)
            else
                @test (pp_name(u), a, instance.id, got) == (pp_name(u), a, instance.id, e)
            end
        end
    end
end

# --- test_permission_policies.py -------------------------------------------------------------------------------------

"Wagtail's PermissionPolicyTestCase.setUp (test_permission_policies.py): model permissions, users and images."
function pp_setup()
    add, change, delete = pp_perm(Image, "add_image"), pp_perm(Image, "change_image"), pp_perm(Image, "delete_image")
    image_adders = pp_group("Image adders", [add])
    image_changers = pp_group("Image changers", [change])
    superuser = pp_user("superuser"; superuser = true)
    inactive_superuser = pp_user("inactivesuperuser"; superuser = true, active = false)
    image_adder = pp_user("imageadder"; groups = [image_adders])
    oneoff_image_adder = pp_user("oneoffimageadder"; perms = [add])
    inactive_image_adder = pp_user("inactiveimageadder"; groups = [image_adders], active = false)
    image_changer = pp_user("imagechanger"; groups = [image_changers])
    oneoff_image_changer = pp_user("oneoffimagechanger"; perms = [change])
    inactive_image_changer = pp_user("inactiveimagechanger"; groups = [image_changers], active = false)
    oneoff_image_deleter = pp_user("oneoffimagedeleter"; perms = [delete])
    useless_user = pp_user("uselessuser")
    anonymous_user = Juango.AnonymousUser()
    Juango.add_root!(Collection; name = "Root")     # (the images' collection)
    adder_image = create(Image; title = "imageadder's image", file = pp_image_file(), uploaded_by_user = image_adder)
    useless_image = create(Image; title = "uselessuser's image", file = pp_image_file(), uploaded_by_user = useless_user)
    anonymous_image = create(Image; title = "anonymous image", file = pp_image_file())
    active_users = [superuser, image_adder, oneoff_image_adder, image_changer, oneoff_image_changer, oneoff_image_deleter, useless_user]
    all_users = vcat(active_users, [inactive_superuser, inactive_image_adder, inactive_image_changer, anonymous_user])
    (; superuser, inactive_superuser, image_adder, oneoff_image_adder, inactive_image_adder, image_changer,
       oneoff_image_changer, inactive_image_changer, oneoff_image_deleter, useless_user, anonymous_user,
       adder_image, useless_image, anonymous_image, active_users, all_users,
       all_images = [adder_image, useless_image, anonymous_image])
end

@testset "wagtail test_permission_policies: TestBlanketPermissionPolicy" begin
    pp_block() do
        s = pp_setup()
        p = BlanketPermissionPolicy(Image)
        # test_user_has_permission
        pp_matrix(p, [(u, true, true, true, true) for u in s.all_users])
        # test_user_has_any_permission
        for u in s.all_users
            @test user_has_any_permission(p, u, ["add", "change"])
        end
        # test_users_with_permission
        @test pp_users(users_with_permission(p, "add")) == pp_ids(s.active_users)
        # test_users_with_any_permission
        @test pp_users(users_with_any_permission(p, ["add", "change"])) == pp_ids(s.active_users)
        # test_user_has_permission_for_instance
        pp_instance_matrix(p, s.adder_image, [(u, true, true, true) for u in s.all_users])
        # test_user_has_any_permission_for_instance
        for u in s.all_users
            @test user_has_any_permission_for_instance(p, u, ["change", "delete"], s.adder_image)
        end
        # test_instances_user_has_permission_for
        for u in s.all_users
            @test pp_ids(instances_user_has_permission_for(p, u, "change")) == pp_ids(s.all_images)
        end
        # test_instances_user_has_any_permission_for
        for u in s.all_users
            @test pp_ids(instances_user_has_any_permission_for(p, u, ["change", "delete"])) == pp_ids(s.all_images)
        end
        # test_users_with_permission_for_instance
        @test pp_users(users_with_permission_for_instance(p, "change", s.useless_image)) == pp_ids(s.active_users)
        # test_users_with_any_permission_for_instance
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.useless_image)) == pp_ids(s.active_users)
    end
end

@testset "wagtail test_permission_policies: TestAuthenticationOnlyPermissionPolicy" begin
    pp_block() do
        s = pp_setup()
        p = AuthenticationOnlyPermissionPolicy(Image)
        # test_user_has_permission
        pp_matrix(p, [(s.superuser, true, true, true, true),
                      (s.inactive_superuser, false, false, false, false),
                      (s.image_adder, true, true, true, true),
                      (s.oneoff_image_adder, true, true, true, true),
                      (s.inactive_image_adder, false, false, false, false),
                      (s.image_changer, true, true, true, true),
                      (s.oneoff_image_changer, true, true, true, true),
                      (s.inactive_image_changer, false, false, false, false),
                      (s.oneoff_image_deleter, true, true, true, true),
                      (s.useless_user, true, true, true, true),
                      (s.anonymous_user, false, false, false, false)])
        # test_user_has_any_permission
        @test user_has_any_permission(p, s.superuser, ["add", "change"])
        @test !user_has_any_permission(p, s.inactive_superuser, ["add", "change"])
        @test user_has_any_permission(p, s.useless_user, ["add", "change"])
        @test !user_has_any_permission(p, s.anonymous_user, ["add", "change"])
        # test_users_with_permission
        @test pp_users(users_with_permission(p, "add")) == pp_ids(s.active_users)
        # test_users_with_any_permission
        @test pp_users(users_with_any_permission(p, ["add", "change"])) == pp_ids(s.active_users)
        # test_user_has_permission_for_instance
        pp_instance_matrix(p, s.adder_image,
                           [(s.superuser, true, true, true),
                            (s.inactive_superuser, false, false, false),
                            (s.image_adder, true, true, true),
                            (s.oneoff_image_adder, true, true, true),
                            (s.inactive_image_adder, false, false, false),
                            (s.image_changer, true, true, true),
                            (s.oneoff_image_changer, true, true, true),
                            (s.inactive_image_changer, false, false, false),
                            (s.oneoff_image_deleter, true, true, true),
                            (s.useless_user, true, true, true),
                            (s.anonymous_user, false, false, false)])
        # test_user_has_any_permission_for_instance
        @test user_has_any_permission_for_instance(p, s.superuser, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.inactive_superuser, ["change", "delete"], s.adder_image)
        @test user_has_any_permission_for_instance(p, s.useless_user, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.anonymous_user, ["change", "delete"], s.adder_image)
        # test_instances_user_has_permission_for
        @test pp_ids(instances_user_has_permission_for(p, s.superuser, "change")) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_superuser, "change")))
        @test pp_ids(instances_user_has_permission_for(p, s.useless_user, "change")) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.anonymous_user, "change")))
        # test_instances_user_has_any_permission_for
        @test pp_ids(instances_user_has_any_permission_for(p, s.superuser, ["change", "delete"])) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_superuser, ["change", "delete"])))
        @test pp_ids(instances_user_has_any_permission_for(p, s.useless_user, ["change", "delete"])) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.anonymous_user, ["change", "delete"])))
        # test_users_with_permission_for_instance
        @test pp_users(users_with_permission_for_instance(p, "change", s.useless_image)) == pp_ids(s.active_users)
        # test_users_with_any_permission_for_instance
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.useless_image)) == pp_ids(s.active_users)
    end
end

@testset "wagtail test_permission_policies: TestModelPermissionPolicy" begin
    pp_block() do
        s = pp_setup()
        p = ModelPermissionPolicy(Image)
        # test_user_has_permission
        pp_matrix(p, [(s.superuser, true, true, true, true),
                      (s.inactive_superuser, false, false, false, false),
                      (s.image_adder, true, false, false, false),
                      (s.oneoff_image_adder, true, false, false, false),
                      (s.inactive_image_adder, false, false, false, false),
                      (s.image_changer, false, true, false, false),
                      (s.oneoff_image_changer, false, true, false, false),
                      (s.inactive_image_changer, false, false, false, false),
                      (s.oneoff_image_deleter, false, false, true, false),
                      (s.useless_user, false, false, false, false),
                      (s.anonymous_user, false, false, false, false)])
        # test_user_has_any_permission
        @test user_has_any_permission(p, s.superuser, ["add", "change"])
        @test !user_has_any_permission(p, s.inactive_superuser, ["add", "change"])
        @test user_has_any_permission(p, s.image_adder, ["add", "change"])
        @test user_has_any_permission(p, s.oneoff_image_adder, ["add", "change"])
        @test user_has_any_permission(p, s.image_changer, ["add", "change"])
        @test !user_has_any_permission(p, s.image_changer, ["add", "delete"])
        @test !user_has_any_permission(p, s.inactive_image_adder, ["add", "delete"])
        @test !user_has_any_permission(p, s.useless_user, ["add", "change"])
        @test !user_has_any_permission(p, s.anonymous_user, ["add", "change"])
        # test_users_with_permission
        @test pp_users(users_with_permission(p, "add")) == pp_ids([s.superuser, s.image_adder, s.oneoff_image_adder])
        @test pp_users(users_with_permission(p, "change")) == pp_ids([s.superuser, s.image_changer, s.oneoff_image_changer])
        # test_users_with_any_permission
        @test pp_users(users_with_any_permission(p, ["add", "change"])) ==
              pp_ids([s.superuser, s.image_adder, s.oneoff_image_adder, s.image_changer, s.oneoff_image_changer])
        @test pp_users(users_with_any_permission(p, ["change", "delete"])) ==
              pp_ids([s.superuser, s.image_changer, s.oneoff_image_changer, s.oneoff_image_deleter])
        # test_user_has_permission_for_instance
        pp_instance_matrix(p, s.adder_image,
                           [(s.superuser, true, true, true),
                            (s.inactive_superuser, false, false, false),
                            (s.image_adder, false, false, false),
                            (s.oneoff_image_adder, false, false, false),
                            (s.inactive_image_adder, false, false, false),
                            (s.image_changer, true, false, false),
                            (s.oneoff_image_changer, true, false, false),
                            (s.inactive_image_changer, false, false, false),
                            (s.oneoff_image_deleter, false, true, false),
                            (s.useless_user, false, false, false),
                            (s.anonymous_user, false, false, false)])
        # test_user_has_any_permission_for_instance
        @test user_has_any_permission_for_instance(p, s.superuser, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.inactive_superuser, ["change", "delete"], s.adder_image)
        @test user_has_any_permission_for_instance(p, s.image_changer, ["change", "delete"], s.adder_image)
        @test user_has_any_permission_for_instance(p, s.oneoff_image_changer, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.image_adder, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.inactive_image_changer, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.useless_user, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.anonymous_user, ["change", "delete"], s.adder_image)
        # test_instances_user_has_permission_for
        @test pp_ids(instances_user_has_permission_for(p, s.superuser, "change")) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_superuser, "change")))
        @test pp_ids(instances_user_has_permission_for(p, s.image_changer, "change")) == pp_ids(s.all_images)
        @test pp_ids(instances_user_has_permission_for(p, s.oneoff_image_changer, "change")) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.useless_user, "change")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_image_changer, "change")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.image_changer, "delete")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.anonymous_user, "change")))
        # test_instances_user_has_any_permission_for
        @test pp_ids(instances_user_has_any_permission_for(p, s.superuser, ["change", "delete"])) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_superuser, ["change", "delete"])))
        @test pp_ids(instances_user_has_any_permission_for(p, s.image_changer, ["change", "delete"])) == pp_ids(s.all_images)
        @test pp_ids(instances_user_has_any_permission_for(p, s.oneoff_image_changer, ["change", "delete"])) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.useless_user, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_image_changer, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.image_adder, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.anonymous_user, ["change", "delete"])))
        # test_users_with_permission_for_instance
        @test pp_users(users_with_permission_for_instance(p, "change", s.useless_image)) ==
              pp_ids([s.superuser, s.image_changer, s.oneoff_image_changer])
        @test pp_users(users_with_permission_for_instance(p, "delete", s.useless_image)) == pp_ids([s.superuser, s.oneoff_image_deleter])
        # test_users_with_any_permission_for_instance
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.useless_image)) ==
              pp_ids([s.superuser, s.image_changer, s.oneoff_image_changer, s.oneoff_image_deleter])
    end
end

@testset "wagtail test_permission_policies: TestOwnershipPermissionPolicy" begin
    pp_block() do
        s = pp_setup()
        p = OwnershipPermissionPolicy(Image; owner_field_name = :uploaded_by_user)
        # test_user_has_permission
        pp_matrix(p, [(s.superuser, true, true, true, true),
                      (s.inactive_superuser, false, false, false, false),
                      (s.image_adder, true, true, true, false),
                      (s.oneoff_image_adder, true, true, true, false),
                      (s.inactive_image_adder, false, false, false, false),
                      (s.image_changer, false, true, true, false),
                      (s.oneoff_image_changer, false, true, true, false),
                      (s.inactive_image_changer, false, false, false, false),
                      (s.oneoff_image_deleter, false, false, false, false),
                      (s.useless_user, false, false, false, false),
                      (s.anonymous_user, false, false, false, false)])
        # test_user_has_any_permission
        @test user_has_any_permission(p, s.superuser, ["add", "change"])
        @test !user_has_any_permission(p, s.inactive_superuser, ["add", "change"])
        @test user_has_any_permission(p, s.image_changer, ["add", "change"])
        @test user_has_any_permission(p, s.oneoff_image_changer, ["add", "change"])
        @test !user_has_any_permission(p, s.oneoff_image_deleter, ["add", "change"])
        @test !user_has_any_permission(p, s.inactive_image_changer, ["add", "delete"])
        @test !user_has_any_permission(p, s.useless_user, ["add", "change"])
        @test !user_has_any_permission(p, s.anonymous_user, ["add", "change"])
        # test_users_with_permission
        adders_and_changers = pp_ids([s.superuser, s.image_adder, s.oneoff_image_adder, s.image_changer, s.oneoff_image_changer])
        @test pp_users(users_with_permission(p, "add")) == pp_ids([s.superuser, s.image_adder, s.oneoff_image_adder])
        @test pp_users(users_with_permission(p, "change")) == adders_and_changers
        @test pp_users(users_with_permission(p, "delete")) == adders_and_changers
        @test pp_users(users_with_permission(p, "frobnicate")) == pp_ids([s.superuser])
        # test_users_with_any_permission
        @test pp_users(users_with_any_permission(p, ["add", "change"])) == adders_and_changers
        @test pp_users(users_with_any_permission(p, ["add", "frobnicate"])) == pp_ids([s.superuser, s.image_adder, s.oneoff_image_adder])
        # test_user_has_permission_for_instance
        pp_instance_matrix(p, s.adder_image,
                           [(s.superuser, true, true, true),
                            (s.inactive_superuser, false, false, false),
                            (s.image_adder, true, true, false),
                            (s.oneoff_image_adder, false, false, false),
                            (s.inactive_image_adder, false, false, false),
                            (s.image_changer, true, true, false),
                            (s.oneoff_image_changer, true, true, false),
                            (s.inactive_image_changer, false, false, false),
                            (s.oneoff_image_deleter, false, false, false),
                            (s.useless_user, false, false, false),
                            (s.anonymous_user, false, false, false)])
        for image in (s.useless_image, s.anonymous_image)   # (an image with no owner is as one owned by someone else)
            pp_instance_matrix(p, image,
                               [(s.superuser, true, true, true),
                                (s.image_adder, false, false, false),
                                (s.oneoff_image_adder, false, false, false),
                                (s.image_changer, true, true, false),
                                (s.oneoff_image_changer, true, true, false),
                                (s.inactive_superuser, false, false, false),
                                (s.inactive_image_adder, false, false, false),
                                (s.inactive_image_changer, false, false, false),
                                (s.oneoff_image_deleter, false, false, false),
                                (s.useless_user, false, false, false),
                                (s.anonymous_user, false, false, false)])
        end
        # test_user_has_any_permission_for_instance
        @test user_has_any_permission_for_instance(p, s.superuser, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.inactive_superuser, ["change", "delete"], s.adder_image)
        @test user_has_any_permission_for_instance(p, s.image_changer, ["change", "frobnicate"], s.adder_image)
        @test user_has_any_permission_for_instance(p, s.oneoff_image_changer, ["change", "frobnicate"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.oneoff_image_deleter, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.inactive_image_changer, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.useless_user, ["change", "delete"], s.adder_image)
        @test !user_has_any_permission_for_instance(p, s.anonymous_user, ["change", "delete"], s.adder_image)
        # test_instances_user_has_permission_for
        @test pp_ids(instances_user_has_permission_for(p, s.superuser, "change")) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_superuser, "change")))
        @test pp_ids(instances_user_has_permission_for(p, s.image_adder, "change")) == pp_ids([s.adder_image])
        @test pp_ids(instances_user_has_permission_for(p, s.image_adder, "delete")) == pp_ids([s.adder_image])
        @test pp_ids(instances_user_has_permission_for(p, s.image_changer, "change")) == pp_ids(s.all_images)
        @test pp_ids(instances_user_has_permission_for(p, s.oneoff_image_changer, "change")) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_image_changer, "change")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.useless_user, "change")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.anonymous_user, "change")))
        # test_instances_user_has_any_permission_for
        @test pp_ids(instances_user_has_any_permission_for(p, s.superuser, ["change", "delete"])) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_superuser, ["change", "delete"])))
        @test pp_ids(instances_user_has_any_permission_for(p, s.image_adder, ["delete", "frobnicate"])) == pp_ids([s.adder_image])
        @test pp_ids(instances_user_has_any_permission_for(p, s.oneoff_image_changer, ["delete", "frobnicate"])) == pp_ids(s.all_images)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.useless_user, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_image_changer, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.oneoff_image_deleter, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.anonymous_user, ["change", "delete"])))
        # test_users_with_permission_for_instance
        owner_and_changers = pp_ids([s.superuser, s.image_adder, s.image_changer, s.oneoff_image_changer])
        changers = pp_ids([s.superuser, s.image_changer, s.oneoff_image_changer])
        @test pp_users(users_with_permission_for_instance(p, "change", s.adder_image)) == owner_and_changers
        @test pp_users(users_with_permission_for_instance(p, "delete", s.adder_image)) == owner_and_changers
        @test pp_users(users_with_permission_for_instance(p, "frobnicate", s.adder_image)) == pp_ids([s.superuser])
        @test pp_users(users_with_permission_for_instance(p, "change", s.useless_image)) == changers
        @test pp_users(users_with_permission_for_instance(p, "change", s.anonymous_image)) == changers
        # test_users_with_any_permission_for_instance
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "frobnicate"], s.adder_image)) == owner_and_changers
    end
end

# --- test_collection_permission_policies.py --------------------------------------------------------------------------

"""
Wagtail's PermissionPolicyTestCase.setUp (test_collection_permission_policies.py): permissions given to groups at the
root collection and at "Reports", users in those groups, and images (Wagtail's documents) in the two collections.
"""
function pp_collection_setup()
    add, change, choose = pp_perm(Image, "add_image"), pp_perm(Image, "change_image"), pp_perm(Image, "choose_image")
    root_collection = Juango.add_root!(Collection; name = "Root")
    reports_collection = add_child!(root_collection; name = "Reports")
    doc_changers = pp_group("Document changers")
    create(GroupCollectionPermission; group = doc_changers, collection = root_collection, permission = change)
    report_changers = pp_group("Report changers")
    create(GroupCollectionPermission; group = report_changers, collection = reports_collection, permission = change)
    report_adders = pp_group("Report adders")
    create(GroupCollectionPermission; group = report_adders, collection = reports_collection, permission = add)
    report_choosers = pp_group("Report choosers")
    create(GroupCollectionPermission; group = report_choosers, collection = reports_collection, permission = choose)
    superuser = pp_user("superuser"; superuser = true)
    inactive_superuser = pp_user("inactivesuperuser"; superuser = true, active = false)
    doc_changer = pp_user("docchanger"; groups = [doc_changers])
    inactive_doc_changer = pp_user("inactivedocchanger"; groups = [doc_changers], active = false)
    report_changer = pp_user("reportchanger"; groups = [report_changers])
    report_adder = pp_user("reportadder"; groups = [report_adders])
    report_chooser = pp_user("reportchooser"; groups = [report_choosers])
    useless_user = pp_user("uselessuser")
    anonymous_user = Juango.AnonymousUser()
    img(title, collection, owner = nothing) =
        create(Image; title = title, file = pp_image_file(), collection = collection, uploaded_by_user = owner)
    changer_doc = img("reportchanger's document", root_collection, report_changer)
    changer_report = img("reportchanger's report", reports_collection, report_changer)
    adder_report = img("reportadder's report", reports_collection, report_adder)
    useless_report = img("uselessuser's report", reports_collection, useless_user)
    anonymous_report = img("anonymous report", reports_collection)
    (; root_collection, reports_collection, superuser, inactive_superuser, doc_changer, inactive_doc_changer,
       report_changer, report_adder, report_chooser, useless_user, anonymous_user,
       changer_doc, changer_report, adder_report, useless_report, anonymous_report,
       all_docs = [changer_doc, changer_report, adder_report, useless_report, anonymous_report],
       reports = [changer_report, adder_report, useless_report, anonymous_report])
end

@testset "wagtail test_collection_permission_policies: TestCollectionPermissionPolicy" begin
    pp_block() do
        s = pp_collection_setup()
        p = CollectionPermissionPolicy(Image)
        acts = ("add", "change", "delete", "frobnicate", "choose")
        # test_user_has_permission
        pp_matrix(p, [(s.superuser, true, true, true, true, true),
                      (s.inactive_superuser, false, false, false, false, false),
                      (s.doc_changer, false, true, false, false, false),
                      (s.inactive_doc_changer, false, false, false, false, false),
                      (s.report_changer, false, true, false, false, false),
                      (s.report_adder, true, false, false, false, false),
                      (s.report_chooser, false, false, false, false, true),
                      (s.useless_user, false, false, false, false, false),
                      (s.anonymous_user, false, false, false, false, false)], acts)
        # test_user_has_any_permission
        @test user_has_any_permission(p, s.superuser, ["add", "change"])
        @test !user_has_any_permission(p, s.inactive_superuser, ["add", "change"])
        @test user_has_any_permission(p, s.report_changer, ["add", "change"])
        @test user_has_any_permission(p, s.report_adder, ["add", "change"])
        @test user_has_any_permission(p, s.report_chooser, ["change", "choose"])
        @test !user_has_any_permission(p, s.anonymous_user, ["add", "change"])
        # test_users_with_any_permission
        @test pp_users(users_with_any_permission(p, ["add", "change", "choose"])) ==
              pp_ids([s.superuser, s.doc_changer, s.report_changer, s.report_adder, s.report_chooser])
        # test_users_with_permission
        @test pp_users(users_with_permission(p, "change")) == pp_ids([s.superuser, s.doc_changer, s.report_changer])
        @test pp_users(users_with_permission(p, "choose")) == pp_ids([s.superuser, s.report_chooser])
        @test pp_users(users_with_permission(p, "frobnicate")) == pp_ids([s.superuser])
        # test_user_has_permission_for_instance
        iacts = ("change", "delete", "frobnicate", "choose")
        pp_instance_matrix(p, s.changer_doc,
                           [(s.superuser, true, true, true, true),
                            (s.inactive_superuser, false, false, false, false),
                            (s.doc_changer, true, false, false, false),
                            (s.inactive_doc_changer, false, false, false, false),
                            (s.report_changer, false, false, false, false),
                            (s.report_adder, false, false, false, false),
                            (s.report_chooser, false, false, false, false),
                            (s.useless_user, false, false, false, false),
                            (s.anonymous_user, false, false, false, false)], iacts)
        pp_instance_matrix(p, s.useless_report,
                           [(s.superuser, true, true, true, true),
                            (s.inactive_superuser, false, false, false, false),
                            (s.doc_changer, true, false, false, false),
                            (s.inactive_doc_changer, false, false, false, false),
                            (s.report_changer, true, false, false, false),
                            (s.report_adder, false, false, false, false),
                            (s.report_chooser, false, false, false, true),
                            (s.useless_user, false, false, false, false),
                            (s.anonymous_user, false, false, false, false)], iacts)
        # test_user_has_any_permission_for_instance
        @test user_has_any_permission_for_instance(p, s.report_changer, ["change", "delete"], s.useless_report)
        @test !user_has_any_permission_for_instance(p, s.report_changer, ["change", "delete"], s.changer_doc)
        @test user_has_any_permission_for_instance(p, s.report_chooser, ["change", "delete", "choose"], s.useless_report)
        @test !user_has_any_permission_for_instance(p, s.anonymous_user, ["change", "delete"], s.changer_doc)
        # test_instances_user_has_permission_for
        @test pp_ids(instances_user_has_permission_for(p, s.superuser, "change")) == pp_ids(s.all_docs)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_superuser, "change")))
        @test pp_ids(instances_user_has_permission_for(p, s.doc_changer, "change")) == pp_ids(s.all_docs)
        @test pp_ids(instances_user_has_permission_for(p, s.report_changer, "change")) == pp_ids(s.reports)
        @test pp_ids(instances_user_has_permission_for(p, s.report_chooser, "choose")) == pp_ids(s.reports)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.useless_user, "change")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.anonymous_user, "change")))
        # test_instances_user_has_any_permission_for
        @test pp_ids(instances_user_has_any_permission_for(p, s.superuser, ["change", "delete"])) == pp_ids(s.all_docs)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_superuser, ["change", "delete"])))
        @test pp_ids(instances_user_has_any_permission_for(p, s.doc_changer, ["change", "delete"])) == pp_ids(s.all_docs)
        @test pp_ids(instances_user_has_any_permission_for(p, s.report_changer, ["change", "delete"])) == pp_ids(s.reports)
        @test pp_ids(instances_user_has_any_permission_for(p, s.report_chooser, ["change", "delete", "choose"])) == pp_ids(s.reports)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.useless_user, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.anonymous_user, ["change", "delete"])))
        # test_users_with_permission_for_instance
        root_changers = pp_ids([s.superuser, s.doc_changer])
        report_changers = pp_ids([s.superuser, s.doc_changer, s.report_changer])
        @test pp_users(users_with_permission_for_instance(p, "change", s.changer_doc)) == root_changers
        @test pp_users(users_with_permission_for_instance(p, "change", s.adder_report)) == report_changers
        @test pp_users(users_with_permission_for_instance(p, "change", s.changer_report)) == report_changers
        @test pp_users(users_with_permission_for_instance(p, "choose", s.useless_report)) == pp_ids([s.superuser, s.report_chooser])
        @test pp_users(users_with_permission_for_instance(p, "change", s.useless_report)) == report_changers
        @test pp_users(users_with_permission_for_instance(p, "change", s.anonymous_report)) == report_changers
        # test_users_with_any_permission_for_instance
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.changer_doc)) == root_changers
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.adder_report)) == report_changers
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete", "choose"], s.useless_report)) ==
              pp_ids([s.superuser, s.doc_changer, s.report_changer, s.report_chooser])
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.useless_report)) == report_changers
        @test pp_users(users_with_any_permission_for_instance(p, ["delete", "frobnicate"], s.useless_report)) == pp_ids([s.superuser])
        # test_collections_user_has_permission_for
        both = pp_ids([s.root_collection, s.reports_collection])
        reports = pp_ids([s.reports_collection])
        @test pp_ids(collections_user_has_permission_for(p, s.superuser, "change")) == both
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.inactive_superuser, "change")))
        @test pp_ids(collections_user_has_permission_for(p, s.doc_changer, "change")) == both
        @test pp_ids(collections_user_has_permission_for(p, s.report_changer, "change")) == reports
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.report_adder, "change")))
        @test pp_ids(collections_user_has_permission_for(p, s.report_adder, "add")) == reports
        @test pp_ids(collections_user_has_permission_for(p, s.report_chooser, "choose")) == reports
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.useless_user, "change")))
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.anonymous_user, "change")))
        # test_collections_user_has_any_permission_for
        @test pp_ids(collections_user_has_any_permission_for(p, s.superuser, ["change", "delete"])) == both
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.inactive_superuser, ["change", "delete"])))
        @test pp_ids(collections_user_has_any_permission_for(p, s.doc_changer, ["change", "delete"])) == both
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_changer, ["change", "delete"])) == reports
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.report_adder, ["change", "delete"])))
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_adder, ["add", "delete"])) == reports
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_chooser, ["change", "delete", "choose"])) == reports
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.useless_user, ["change", "delete"])))
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.anonymous_user, ["change", "delete"])))
    end
end

@testset "wagtail test_collection_permission_policies: TestCollectionOwnershipPermissionPolicy" begin
    pp_block() do
        s = pp_collection_setup()
        p = CollectionOwnershipPermissionPolicy(Image; owner_field_name = :uploaded_by_user)
        acts = ("add", "change", "delete", "frobnicate", "choose")
        # test_user_has_permission
        pp_matrix(p, [(s.superuser, true, true, true, true, true),
                      (s.inactive_superuser, false, false, false, false, false),
                      (s.doc_changer, false, true, true, false, false),
                      (s.inactive_doc_changer, false, false, false, false, false),
                      (s.report_changer, false, true, true, false, false),
                      (s.report_adder, true, true, true, false, false),
                      (s.report_chooser, false, false, false, false, true),
                      (s.useless_user, false, false, false, false, false),
                      (s.anonymous_user, false, false, false, false, false)], acts)
        # test_user_has_any_permission
        @test user_has_any_permission(p, s.superuser, ["add", "change"])
        @test !user_has_any_permission(p, s.inactive_superuser, ["add", "change"])
        @test user_has_any_permission(p, s.report_changer, ["add", "delete"])
        @test user_has_any_permission(p, s.report_adder, ["add", "change"])
        @test user_has_any_permission(p, s.report_adder, ["change", "delete"])
        @test user_has_any_permission(p, s.report_chooser, ["change", "choose"])
        @test !user_has_any_permission(p, s.anonymous_user, ["add", "change"])
        # test_users_with_any_permission
        @test pp_users(users_with_any_permission(p, ["add", "change", "choose"])) ==
              pp_ids([s.superuser, s.doc_changer, s.report_changer, s.report_adder, s.report_chooser])
        # test_users_with_permission
        @test pp_users(users_with_permission(p, "change")) == pp_ids([s.superuser, s.doc_changer, s.report_changer, s.report_adder])
        @test pp_users(users_with_permission(p, "choose")) == pp_ids([s.superuser, s.report_chooser])
        @test pp_users(users_with_permission(p, "frobnicate")) == pp_ids([s.superuser])
        # test_user_has_permission_for_instance
        iacts = ("change", "delete", "frobnicate", "choose")
        pp_instance_matrix(p, s.changer_doc,
                           [(s.superuser, true, true, true, true),
                            (s.inactive_superuser, false, false, false, false),
                            (s.doc_changer, true, true, false, false),
                            (s.inactive_doc_changer, false, false, false, false),
                            (s.report_changer, false, false, false, false),
                            (s.report_adder, false, false, false, false),
                            (s.report_chooser, false, false, false, false),
                            (s.useless_user, false, false, false, false),
                            (s.anonymous_user, false, false, false, false)], iacts)
        pp_instance_matrix(p, s.useless_report,
                           [(s.superuser, true, true, true, true),
                            (s.inactive_superuser, false, false, false, false),
                            (s.doc_changer, true, true, false, false),
                            (s.inactive_doc_changer, false, false, false, false),
                            (s.report_changer, true, true, false, false),
                            (s.report_adder, false, false, false, false),
                            (s.report_chooser, false, false, false, true),
                            (s.useless_user, false, false, false, false),
                            (s.anonymous_user, false, false, false, false)], iacts)
        pp_instance_matrix(p, s.adder_report,
                           [(s.superuser, true, true, true, true),
                            (s.inactive_superuser, false, false, false, false),
                            (s.doc_changer, true, true, false, false),
                            (s.inactive_doc_changer, false, false, false, false),
                            (s.report_changer, true, true, false, false),
                            (s.report_adder, true, true, false, false),
                            (s.report_chooser, false, false, false, true),
                            (s.useless_user, false, false, false, false),
                            (s.anonymous_user, false, false, false, false)], iacts)
        # test_user_has_any_permission_for_instance
        @test user_has_any_permission_for_instance(p, s.report_changer, ["change", "delete"], s.useless_report)
        @test !user_has_any_permission_for_instance(p, s.report_changer, ["change", "delete"], s.changer_doc)
        @test !user_has_any_permission_for_instance(p, s.report_adder, ["change", "delete"], s.changer_doc)
        @test user_has_any_permission_for_instance(p, s.report_adder, ["change", "delete"], s.adder_report)
        @test user_has_any_permission_for_instance(p, s.report_chooser, ["change", "delete", "choose"], s.useless_report)
        @test !user_has_any_permission_for_instance(p, s.anonymous_user, ["change", "delete"], s.changer_doc)
        # test_instances_user_has_permission_for
        @test pp_ids(instances_user_has_permission_for(p, s.superuser, "change")) == pp_ids(s.all_docs)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_superuser, "change")))
        @test pp_ids(instances_user_has_permission_for(p, s.doc_changer, "change")) == pp_ids(s.all_docs)
        @test pp_ids(instances_user_has_permission_for(p, s.report_changer, "change")) == pp_ids(s.reports)
        @test pp_ids(instances_user_has_permission_for(p, s.report_chooser, "choose")) == pp_ids(s.reports)
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.useless_user, "change")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.anonymous_user, "change")))
        @test pp_ids(instances_user_has_permission_for(p, s.report_adder, "change")) == pp_ids([s.adder_report])
        # test_instances_user_has_any_permission_for
        @test pp_ids(instances_user_has_any_permission_for(p, s.superuser, ["change", "delete"])) == pp_ids(s.all_docs)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_superuser, ["change", "delete"])))
        @test pp_ids(instances_user_has_any_permission_for(p, s.doc_changer, ["change", "delete"])) == pp_ids(s.all_docs)
        @test pp_ids(instances_user_has_any_permission_for(p, s.report_changer, ["change", "delete"])) == pp_ids(s.reports)
        @test pp_ids(instances_user_has_any_permission_for(p, s.report_chooser, ["change", "delete", "choose"])) == pp_ids(s.reports)
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.useless_user, ["change", "delete"])))
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.anonymous_user, ["change", "delete"])))
        @test pp_ids(instances_user_has_any_permission_for(p, s.report_adder, ["change", "delete"])) == pp_ids([s.adder_report])
        # test_users_with_permission_for_instance
        root_changers = pp_ids([s.superuser, s.doc_changer])
        report_changers = pp_ids([s.superuser, s.doc_changer, s.report_changer])
        report_changers_and_owner = pp_ids([s.superuser, s.doc_changer, s.report_changer, s.report_adder])
        @test pp_users(users_with_permission_for_instance(p, "change", s.changer_doc)) == root_changers
        @test pp_users(users_with_permission_for_instance(p, "change", s.changer_report)) == report_changers
        @test pp_users(users_with_permission_for_instance(p, "change", s.adder_report)) == report_changers_and_owner
        @test pp_users(users_with_permission_for_instance(p, "choose", s.useless_report)) == pp_ids([s.superuser, s.report_chooser])
        @test pp_users(users_with_permission_for_instance(p, "change", s.useless_report)) == report_changers
        @test pp_users(users_with_permission_for_instance(p, "change", s.anonymous_report)) == report_changers
        # test_users_with_any_permission_for_instance
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.changer_doc)) == root_changers
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.adder_report)) == report_changers_and_owner
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete", "choose"], s.useless_report)) ==
              pp_ids([s.superuser, s.doc_changer, s.report_changer, s.report_chooser])
        @test pp_users(users_with_any_permission_for_instance(p, ["change", "delete"], s.useless_report)) == report_changers
        @test pp_users(users_with_any_permission_for_instance(p, ["delete", "frobnicate"], s.useless_report)) == report_changers
        # test_collections_user_has_permission_for
        both = pp_ids([s.root_collection, s.reports_collection])
        reports = pp_ids([s.reports_collection])
        @test pp_ids(collections_user_has_permission_for(p, s.superuser, "change")) == both
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.inactive_superuser, "change")))
        @test pp_ids(collections_user_has_permission_for(p, s.doc_changer, "change")) == both
        @test pp_ids(collections_user_has_permission_for(p, s.report_changer, "change")) == reports
        @test pp_ids(collections_user_has_permission_for(p, s.report_adder, "change")) == reports
        @test pp_ids(collections_user_has_permission_for(p, s.report_adder, "add")) == reports
        @test pp_ids(collections_user_has_permission_for(p, s.report_chooser, "choose")) == reports
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.useless_user, "change")))
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.anonymous_user, "change")))
        # test_collections_user_has_any_permission_for
        @test pp_ids(collections_user_has_any_permission_for(p, s.superuser, ["change", "delete"])) == both
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.inactive_superuser, ["change", "delete"])))
        @test pp_ids(collections_user_has_any_permission_for(p, s.doc_changer, ["change", "delete"])) == both
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_changer, ["change", "delete"])) == reports
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_adder, ["change", "delete"])) == reports
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_adder, ["add", "delete"])) == reports
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_chooser, ["change", "delete", "choose"])) == reports
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.useless_user, ["change", "delete"])))
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.anonymous_user, ["change", "delete"])))
    end
end

"Wagtail's TestCollectionManagementPermission.setUp: collection permissions given at \"Reports\", below the root."
function pp_management_setup()
    add, change, delete = pp_perm(Collection, "add_collection"), pp_perm(Collection, "change_collection"), pp_perm(Collection, "delete_collection")
    root_collection = Juango.add_root!(Collection; name = "Root")
    reports_collection = add_child!(root_collection; name = "Reports")
    reports_2020_collection = add_child!(reports_collection; name = "Reports 2020")
    superuser = pp_user("superuser"; superuser = true)
    inactive_superuser = pp_user("inactivesuperuser"; superuser = true, active = false)
    report_changers = pp_group("Report changers")
    create(GroupCollectionPermission; group = report_changers, collection = reports_collection, permission = change)
    report_changer = pp_user("reportchanger"; groups = [report_changers])
    report_adders = pp_group("Report adders")
    create(GroupCollectionPermission; group = report_adders, collection = reports_collection, permission = add)
    report_adder = pp_user("reportadder"; groups = [report_adders])
    report_deleters = pp_group("Report deleters")
    create(GroupCollectionPermission; group = report_deleters, collection = reports_collection, permission = delete)
    report_deleter = pp_user("reportdeleter"; groups = [report_deleters])
    useless_user = pp_user("uselessuser")
    anonymous_user = Juango.AnonymousUser()
    (; root_collection, reports_collection, reports_2020_collection, superuser, inactive_superuser, report_changer,
       report_adder, report_deleter, useless_user, anonymous_user)
end

@testset "wagtail test_collection_permission_policies: TestCollectionManagementPermission" begin
    pp_block() do
        s = pp_management_setup()
        p = CollectionManagementPermissionPolicy(Collection)
        # test_user_has_permission
        pp_matrix(p, [(s.superuser, true, true, true, true),
                      (s.inactive_superuser, false, false, false, false),
                      (s.report_changer, false, true, false, false),
                      (s.report_adder, true, false, false, false),
                      (s.report_deleter, false, false, true, false),
                      (s.useless_user, false, false, false, false),
                      (s.anonymous_user, false, false, false, false)])
        # test_user_has_any_permission
        for u in (s.superuser, s.report_changer, s.report_adder, s.report_deleter)
            @test user_has_any_permission(p, u, ["add", "change", "delete"])
        end
        for u in (s.inactive_superuser, s.useless_user, s.anonymous_user)
            @test !user_has_any_permission(p, u, ["add", "change", "delete"])
        end
        # test_users_with_any_permission
        @test pp_users(users_with_any_permission(p, ["add", "change", "delete"])) ==
              pp_ids([s.superuser, s.report_changer, s.report_adder, s.report_deleter])
        # test_users_with_permission
        @test pp_users(users_with_permission(p, "change")) == pp_ids([s.superuser, s.report_changer])
        @test pp_users(users_with_permission(p, "frobnicate")) == pp_ids([s.superuser])
        # test_only_superuser_has_permission_for_root_collection
        pp_instance_matrix(p, s.root_collection,
                           [(s.superuser, true, true, true),
                            (s.inactive_superuser, false, false, false),
                            (s.report_changer, false, false, false),
                            (s.report_adder, false, false, false),
                            (s.report_deleter, false, false, false),
                            (s.useless_user, false, false, false),
                            (s.anonymous_user, false, false, false)])
        # test_user_has_permission_for_instance
        for c in (s.reports_collection, s.reports_2020_collection)
            pp_instance_matrix(p, c,
                               [(s.superuser, true, true, true),
                                (s.inactive_superuser, false, false, false),
                                (s.report_changer, true, false, false),
                                (s.report_deleter, false, true, false),
                                (s.useless_user, false, false, false),
                                (s.anonymous_user, false, false, false)])
        end
        # test_user_has_any_permission_for_instance
        for u in (s.superuser, s.report_changer, s.report_adder, s.report_deleter)
            @test user_has_any_permission_for_instance(p, u, ["add", "change", "delete"], s.reports_collection)
        end
        @test !user_has_any_permission_for_instance(p, s.report_adder, ["add", "change", "delete"], s.root_collection)
        @test user_has_any_permission_for_instance(p, s.superuser, ["add", "change", "delete"], s.root_collection)
        all3 = pp_ids([s.root_collection, s.reports_collection, s.reports_2020_collection])
        below = pp_ids([s.reports_collection, s.reports_2020_collection])
        # test_instances_user_has_permission_for
        @test pp_ids(instances_user_has_permission_for(p, s.superuser, "change")) == all3
        @test pp_ids(instances_user_has_permission_for(p, s.report_adder, "add")) == below
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.report_adder, "change")))
        @test isempty(pp_ids(instances_user_has_permission_for(p, s.inactive_superuser, "change")))
        # test_instances_user_has_any_permission_for
        @test pp_ids(instances_user_has_any_permission_for(p, s.superuser, ["add", "change"])) == all3
        @test pp_ids(instances_user_has_any_permission_for(p, s.report_adder, ["add", "change"])) == below
        @test isempty(pp_ids(instances_user_has_any_permission_for(p, s.inactive_superuser, ["add", "change"])))
        # test_users_with_permission_for_instance
        @test pp_users(users_with_permission_for_instance(p, "change", s.root_collection)) == pp_ids([s.superuser])
        @test pp_users(users_with_permission_for_instance(p, "change", s.reports_collection)) == pp_ids([s.superuser, s.report_changer])
        @test pp_users(users_with_permission_for_instance(p, "add", s.reports_collection)) == pp_ids([s.superuser, s.report_adder])
        # test_users_with_any_permission_for_instance
        @test pp_users(users_with_any_permission_for_instance(p, ["add", "change", "delete"], s.reports_2020_collection)) ==
              pp_ids([s.superuser, s.report_adder, s.report_changer, s.report_deleter])
        # test_collections_user_has_permission_for
        @test pp_ids(collections_user_has_permission_for(p, s.superuser, "change")) == all3
        @test pp_ids(collections_user_has_permission_for(p, s.report_adder, "add")) == below
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.report_adder, "change")))
        @test isempty(pp_ids(collections_user_has_permission_for(p, s.inactive_superuser, "change")))
        # test_collections_user_has_any_permission_for
        @test pp_ids(collections_user_has_any_permission_for(p, s.superuser, ["add", "change"])) == all3
        @test pp_ids(collections_user_has_any_permission_for(p, s.report_adder, ["add", "change"])) == below
        @test isempty(pp_ids(collections_user_has_any_permission_for(p, s.inactive_superuser, ["add", "change"])))
    end
end

# (Wagtail finds a wrong owner_field_name when the policy is first used; here, when it's made)
@testset "policies: a wrong owner_field_name" begin
    pp_block() do
        @test_throws Juango.ImproperlyConfigured OwnershipPermissionPolicy(Image; owner_field_name = :submitted_by)
        @test_throws Juango.ImproperlyConfigured CollectionOwnershipPermissionPolicy(Image; owner_field_name = :submitted_by)
        @test OwnershipPermissionPolicy(Image; owner_field_name = "uploaded_by_user").owner_field_name === :uploaded_by_user
    end
end
