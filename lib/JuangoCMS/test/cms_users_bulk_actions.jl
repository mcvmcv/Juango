# The users' bulk actions (src/admin/users.jl's user_bulk_actions, #431), with Wagtail's own tests ported:
# wagtail/users/tests/test_bulk_actions/test_bulk_delete.py, test_bulk_set_active_state.py and test_bulk_assign_role.py.
# Wagtail's test classes are the testsets, their test methods comments. Left out: test_with_search_backend (CustomUser's
# search fields). Wagtail's users have their email as their username (customuser.CustomUser): here the items show
# usernames, which the tests make the emails. Helpers are named al_.
# julia --project=test lib/JuangoCMS/test/cms_users_bulk_actions.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

"A block with five users (\"al-testuser-1@email.com\"...) and the superuser logged in; `f(c, me, users)`."
function al_bulk_block(f)
    cms_block(; AUTH_PASSWORD_VALIDATORS = Any[]) do
        try
            users = [Juango.create_user("al-testuser-$i@email.com", "testuser$i@email.com", "password-$i") for i in 1:5]
            c = Client(); me = cms_login(c)
            f(c, me, users)
        finally
            delete!(filter(objects(Juango.User); username__startswith = "al-"))
        end
    end
end
"The bulk action's URL for these users (`next`: the users' listing)."
al_bulk_url(action, users; next = true) =
    reverse_url("cmsadmin:wagtail_bulk_action"; app_label = "auth", model_name = "user", action = action) * "?" *
    join(vcat(next ? ["next=" * Juango.urlquote(reverse_url("cmsadmin:wagtailusers_users:index"))] : String[], ["id=$(u.id)" for u in users]), "&")
"Wagtail's register_hook in these tests: answers \"Overridden!\" after checking its arguments."
struct AlBulkHook
    check::Any
end
(h::AlBulkHook)(req, action_type, users, view) = (h.check(req, action_type, users, view); HttpResponse("Overridden!"))
al_bulk_exists(u) = exists(filter(objects(Juango.User); id = u.id))
"Django's assertInHTML for a list of names: `<ul><li>name</li></ul>`, spaces between tags ignored."
al_in_html(needle, html) = occursin(needle, replace(html, r">\s+<" => "><"))

@testset "test_bulk_delete: TestUserDeleteView" begin
    al_bulk_block() do c, me, users
        superuser = Juango.create_user("al-testsuperuser@email.com", "testsuperuser@email.com", "password")
        superuser.is_superuser = true; save!(superuser)
        url = al_bulk_url("delete", users)
        # test_simple
        r = get(c, url)
        @test r.status == 200 && "cms/admin/users/bulk_actions/confirm_bulk_delete.html" in r.templates
        # test_user_permissions_required
        editor = Juango.create_user("al-editor", "editor@example.com", "password")
        Juango.add!(editor.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
        c2 = Client(); force_login!(c2, editor)
        r = get(c2, url)
        @test r.status == 302 && Juango.getheader(r, "Location") == reverse_url("cmsadmin:home")
        # test_user_cannot_delete_self
        self_url = al_bulk_url("delete", [me]; next = false)
        r = get(c, self_url)
        @test r.status == 200
        @test al_in_html("<p>You don't have permission to delete this user</p>", text(r))
        @test al_in_html("<ul><li>$(me.username)</li></ul>", text(r))
        post(c, self_url)
        @test al_bulk_exists(me)
        # test_before_delete_user_hook_post
        with_hook("before_bulk_action", AlBulkHook(function (req, action_type, objs, view)
            @test action_type == "delete" && req isa Juango.Request && view isa JuangoCMS.BulkActionView
            @test Set(u.id for u in objs) == Set(u.id for u in users)
        end)) do
            r = post(c, url)
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test all(al_bulk_exists, users)
        # test_delete_get_with_protected_reference
        protected = users[1]
        ri_capture(() -> create(CT.VariousOnDeleteModel; text = "Undeletable", protected_user = protected))
        r = get(c, url)
        @test r.status == 200
        h = text(r)
        usage = reverse_url("cmsadmin:wagtailusers_users:usage"; pk = protected.id) * "?describe_on_delete=1"
        @test occursin("<a href=\"$usage\">This user is referenced 1 time.</a>", h)
        @test occursin("One or more references to this user prevent it from being deleted.", h)
        main = h[findfirst("id=\"content\"", h)[1]:end]
        @test !occursin("type=\"submit\"", main)
        @test occursin(Regex("<a href=\"" * reverse_url("cmsadmin:wagtailusers_users:index") * "\" class=\"button button-secondary\">Go back</a>"), main)
        # test_delete_post_with_protected_reference
        r = post(c, url)
        @test r.status == 302 && Juango.getheader(r, "Location") == reverse_url("cmsadmin:home")
        @test "Sorry, you do not have permission to access this area." in cms_messages(c, r)
        @test al_bulk_exists(protected)
        delete!(objects(CT.VariousOnDeleteModel))
        # test_user_can_delete_other_superuser
        su_url = al_bulk_url("delete", [superuser]; next = false)
        r = get(c, su_url)
        @test r.status == 200 && "cms/admin/users/bulk_actions/confirm_bulk_delete.html" in r.templates
        r = post(c, su_url)
        @test r.status == 302
        @test count(filter(objects(Juango.User); email = superuser.email)) == 0
        # test_with_search
        Juango.create_user("al-raz", "raz@email.com", "password"; first_name = "Razputin", last_name = "Aquato")
        r = get(c, reverse_url("cmsadmin:wagtail_bulk_action"; app_label = "auth", model_name = "user", action = "delete"); data = Dict("q" => "raz", "id" => "all"))
        @test r.status == 200
        @test occursin("Razputin", text(r)) && !occursin("testuser", text(r))
        # test_after_delete_user_hook
        with_hook("after_bulk_action", AlBulkHook((req, action_type, objs, view) -> @test action_type == "delete" && view isa JuangoCMS.BulkActionView)) do
            r = post(c, url)
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test !any(al_bulk_exists, users)
    end
    # test_bulk_delete
    al_bulk_block() do c, me, users
        r = post(c, al_bulk_url("delete", users))
        @test r.status == 302
        @test !any(al_bulk_exists, users)
        @test "5 users have been deleted" in cms_messages(c, r)
    end
end

@testset "test_bulk_set_active_state: TestUserSetActiveStateView" begin
    al_bulk_block() do c, me, users
        for (i, u) in enumerate(users)
            u.is_active = isodd(i - 1); save!(u)           # (odd numbered users will be active)
        end
        url = al_bulk_url("set_active_state", users)
        # test_simple
        r = get(c, url)
        @test r.status == 200 && "cms/admin/users/bulk_actions/confirm_bulk_set_active_state.html" in r.templates
        # test_user_cannot_mark_self_as_inactive
        r = get(c, al_bulk_url("set_active_state", [me]; next = false))
        @test r.status == 200
        @test al_in_html("<p>You cannot change your own active status</p>", text(r))
        @test al_in_html("<ul><li>$(me.username)</li></ul>", text(r))
        @test get(objects(Juango.User); id = me.id).is_active
        # test_before_toggle_user_hook_post
        with_hook("before_bulk_action", AlBulkHook(function (req, action_type, objs, view)
            @test action_type == "set_active_state" && req isa Juango.Request && view isa JuangoCMS.BulkActionView
            @test Set(u.id for u in objs) == Set(u.id for u in users)
        end)) do
            r = post(c, url, Dict("mark_as_active" => "True"))
            @test r.status == 200 && text(r) == "Overridden!"
        end
        # test_after_toggle_user_hook
        with_hook("after_bulk_action", AlBulkHook(function (req, action_type, objs, view)
            @test action_type == "set_active_state" && Set(u.id for u in objs) == Set(u.id for u in users)
        end)) do
            r = post(c, url, Dict("mark_as_active" => "True"))
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test all(u -> get(objects(Juango.User); id = u.id).is_active, users)
        # test_bulk_toggle
        r = post(c, url, Dict("mark_as_active" => "False"))
        @test r.status == 302
        @test all(u -> !get(objects(Juango.User); id = u.id).is_active, users)
        r = post(c, url, Dict("mark_as_active" => "True"))
        @test r.status == 302
        @test all(u -> get(objects(Juango.User); id = u.id).is_active, users)
        @test "5 users have been marked as active" in cms_messages(c, r)
        # (the user's own state is left alone when they're among them)
        r = post(c, al_bulk_url("set_active_state", vcat(users, [me]); next = false), Dict("mark_as_active" => "False"))
        @test get(objects(Juango.User); id = me.id).is_active
        @test all(u -> !get(objects(Juango.User); id = u.id).is_active, users)
    end
end

@testset "test_bulk_assign_role: TestUserToggleActivityView" begin
    al_bulk_block() do c, me, users
        new_group = create(Juango.Group; name = "cmstest group")
        url = al_bulk_url("assign_role", users)
        in_group(u) = exists(filter(get(objects(Juango.User); id = u.id).groups; name = new_group.name))
        # test_simple
        r = get(c, url)
        @test r.status == 200 && "cms/admin/users/bulk_actions/confirm_bulk_assign_role.html" in r.templates
        # test_before_toggle_user_hook_post
        with_hook("before_bulk_action", AlBulkHook(function (req, action_type, objs, view)
            @test action_type == "assign_role" && req isa Juango.Request && view isa JuangoCMS.BulkActionView
            @test Set(u.id for u in objs) == Set(u.id for u in users)
        end)) do
            r = post(c, url, Dict("role" => string(new_group.id)))
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test !any(in_group, users)
        # test_after_toggle_user_hook
        with_hook("after_bulk_action", AlBulkHook((req, action_type, objs, view) -> @test action_type == "assign_role")) do
            r = post(c, url, Dict("role" => string(new_group.id)))
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test all(in_group, users)
        foreach(u -> Juango.remove!(get(objects(Juango.User); id = u.id).groups, new_group), users)
        # test_bulk_toggle
        r = post(c, url, Dict("role" => string(new_group.id)))
        @test r.status == 302
        @test all(in_group, users)
        @test "5 users have been assigned as cmstest group" in cms_messages(c, r)
        # (no role: the form again, with its error)
        r = post(c, url, Dict("role" => ""))
        @test r.status == 200 && occursin("This field is required.", text(r))
    end
end
