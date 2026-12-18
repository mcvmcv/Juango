# The editor's API tokens (src/admin/api_tokens.jl): Wagtail's wagtail/users/tests/test_api_tokens_admin.py (its test
# methods are comments), and the api_tokens command. Left out: TestAPITokenViewSetRegistration (Wagtail's hook only
# registers the viewset when wagtail.api.v3 is installed; JuangoCMS's menu item is tested instead). Helpers are named v3_tok_.
# julia --project=test lib/JuangoCMS/test/cms_api_tokens_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
Juango.update_permissions!(Any[APIToken])

const V3_TOK_RE = r"wagtail_[0-9A-Za-z]{33}"
v3_tok_url(name; kw...) = reverse_url("cmsadmin:api_tokens_" * name; kw...)
v3_tok_client(u) = (c = Client(); force_login!(c, u); c)
v3_tok_perm(code) = code == "access_admin" ? get(objects(Juango.Permission); codename = "access_admin") :
                    code == "change_user" ? get(objects(Juango.Permission); content_type = get_for_model(Juango.get_user_model()), codename = "change_user") :
                    get(objects(Juango.Permission); content_type = get_for_model(APIToken), codename = code)
"A user with exactly these permissions (Wagtail's `create_user(..., permissions=[...])`)."
function v3_tok_user(name, perms...)
    u = cms_user(name)
    foreach(p -> Juango.add!(u.user_permissions, v3_tok_perm(p)), perms)
    u
end
v3_tok_get(c, name; params = nothing, kw...) =
    get(c, v3_tok_url(name; kw...) * (params === nothing ? "" : "?" * Juango.urlencode([string(k) => string(v) for (k, v) in params])))
v3_tok_has(r, s) = occursin(s, text(r))
v3_tok_actions(t) = String[e.action for e in get_logs_for_instance(t)]
v3_tok_reload(t) = get(objects(APIToken); id = t.id)

@testset "API tokens admin" begin
    cms_block(; fixture = false) do
        root = cms_user("root"; superuser = true)

        # test_index_requires_permission
        @test v3_tok_get(v3_tok_client(root), "index").status == 200
        @test v3_tok_get(v3_tok_client(cms_user("editor")), "index").status == 302
        # test_index_requires_apitoken_permission
        @test v3_tok_get(v3_tok_client(v3_tok_user("editor2", "access_admin")), "index").status == 302

        # test_get_add_form
        r = v3_tok_get(v3_tok_client(root), "add")
        @test r.status == 200 && v3_tok_has(r, "name=\"name\"") && v3_tok_has(r, "name=\"user\"")

        # test_create_shows_secret_on_post_response, test_create_logs_action
        c = v3_tok_client(root)
        r = post(c, v3_tok_url("add"), Dict("user" => string(root.id), "name" => "deploy bot"))
        token = only(collect(objects(APIToken)))
        @test r.status == 200 && v3_tok_has(r, token.prefix)
        matches = [m.match for m in eachmatch(V3_TOK_RE, text(r))]
        @test length(matches) == 1
        plaintext = matches[1]
        @test validate_api_token_format(plaintext) && hash_api_token(plaintext) == token.key_hash
        ri = v3_tok_get(c, "index")
        @test !v3_tok_has(ri, plaintext) && v3_tok_has(ri, token.prefix)
        @test "wagtail.apitoken.create" in v3_tok_actions(token)
        Juango.delete!(objects(APIToken))

        # test_self_service_create_without_cross_user_perm
        plain = v3_tok_user("plain", "access_admin", "add_apitoken")
        r = post(v3_tok_client(plain), v3_tok_url("add"), Dict("user" => string(plain.id), "name" => "my token"))
        @test r.status == 200 && only(collect(objects(APIToken))).user_id == plain.id
        Juango.delete!(objects(APIToken))

        # test_create_for_other_user_requires_change_user_perm
        other = cms_user("other")
        r = post(v3_tok_client(plain), v3_tok_url("add"), Dict("user" => string(other.id), "name" => "not allowed"))
        @test r.status == 200 && haskey(r.context["form"].errors, :user) && count(objects(APIToken)) == 0

        # test_manager_cannot_create_token_for_superuser
        mgr = v3_tok_user("mgr", "access_admin", "add_apitoken", "change_user")
        r = post(v3_tok_client(mgr), v3_tok_url("add"), Dict("user" => string(root.id), "name" => "escalation attempt"))
        @test r.status == 200 && haskey(r.context["form"].errors, :user) && count(objects(APIToken)) == 0
        # (but may for a non-superuser)
        r = post(v3_tok_client(mgr), v3_tok_url("add"), Dict("user" => string(other.id), "name" => "for other"))
        @test r.status == 200 && only(collect(objects(APIToken))).user_id == other.id
        Juango.delete!(objects(APIToken))

        # test_index_links_to_edit_and_revoke
        token, _ = create_api_token!(; user = root, name = "deploy bot")
        r = v3_tok_get(v3_tok_client(root), "index")
        @test r.status == 200 && v3_tok_has(r, v3_tok_url("edit"; pk = token.id)) && v3_tok_has(r, v3_tok_url("delete"; pk = token.id))
        @test v3_tok_has(r, "Revoke") && !v3_tok_has(r, ">Delete<")

        # test_revoke_confirmation_uses_revoke_labels
        r = v3_tok_get(v3_tok_client(root), "delete"; pk = token.id)
        @test r.status == 200 && v3_tok_has(r, "Revoke") && v3_tok_has(r, "Are you sure you want to revoke this API token?")
        @test v3_tok_has(r, "Yes, revoke") && v3_tok_has(r, "No, don't revoke")
        @test !v3_tok_has(r, "Yes, delete") && !v3_tok_has(r, "No, don't delete")
        r = v3_tok_get(v3_tok_client(root), "edit"; pk = token.id)
        @test v3_tok_has(r, "Revoke") && !v3_tok_has(r, ">Delete<")

        # test_edit_status_reflects_active_and_revoked
        @test v3_tok_has(r, "Active") && !v3_tok_has(r, "Status: Live")
        # test_edit_usage_shows_last_used
        @test v3_tok_has(r, "Never") && !v3_tok_has(r, v3_tok_url("usage"; pk = token.id))
        token.last_used_at = JuangoCMS.timezone_now(); save!(token; update_fields = [:last_used_at])
        r = v3_tok_get(v3_tok_client(root), "edit"; pk = token.id)
        @test v3_tok_has(r, "just now") && !v3_tok_has(r, "Never")
        revoke_api_token!(token)
        r = v3_tok_get(v3_tok_client(root), "edit"; pk = token.id)
        @test v3_tok_has(r, "Revoked") && !v3_tok_has(r, "Active")
        Juango.delete!(objects(APIToken))

        # test_index_scoping
        create_api_token!(; user = root, name = "root token")
        create_api_token!(; user = cms_user("plain2"), name = "plain token")
        viewer_mgr = v3_tok_user("vmgr", "access_admin", "view_apitoken", "change_user")
        r = v3_tok_get(v3_tok_client(viewer_mgr), "index")
        @test v3_tok_has(r, "plain token") && !v3_tok_has(r, "root token")
        r = v3_tok_get(v3_tok_client(root), "index")
        @test v3_tok_has(r, "root token") && v3_tok_has(r, "plain token")
        Juango.delete!(objects(APIToken))

        # test_index_unfiltered_self_service_scope
        viewer = v3_tok_user("viewer", "access_admin", "view_apitoken")
        create_api_token!(; user = viewer, name = "mine")
        create_api_token!(; user = other, name = "theirs")
        r = v3_tok_get(v3_tok_client(viewer), "index")
        @test v3_tok_has(r, "mine") && !v3_tok_has(r, "theirs")
        # test_crafted_user_filter_cannot_bypass_scope
        r = v3_tok_get(v3_tok_client(viewer), "index"; params = ["user" => other.id])
        @test !v3_tok_has(r, "theirs")
        Juango.delete!(objects(APIToken))

        # test_filter_by_user
        p3 = cms_user("plain3")
        create_api_token!(; user = p3, name = "plain token")
        create_api_token!(; user = other, name = "other token")
        r = v3_tok_get(v3_tok_client(viewer_mgr), "index"; params = ["user" => p3.id])
        @test v3_tok_has(r, "plain token") && !v3_tok_has(r, "other token")
        Juango.delete!(objects(APIToken))

        # test_filter_created_range
        today = Date(JuangoCMS.timezone_now())
        t, _ = create_api_token!(; user = root, name = "dated token")
        t.created = JuangoCMS.timezone_now() - Day(10); save!(t; update_fields = [:created])
        rc = v3_tok_client(root)
        @test v3_tok_has(v3_tok_get(rc, "index"; params = ["created_from" => today - Day(30), "created_to" => today - Day(5)]), "dated token")
        @test !v3_tok_has(v3_tok_get(rc, "index"; params = ["created_from" => today, "created_to" => today]), "dated token")
        # test_filter_last_used_at_range
        u, _ = create_api_token!(; user = root, name = "used token")
        u.last_used_at = JuangoCMS.timezone_now() - Day(3); save!(u; update_fields = [:last_used_at])
        @test v3_tok_has(v3_tok_get(rc, "index"; params = ["last_used_at_from" => today - Day(7), "last_used_at_to" => today]), "used token")
        @test !v3_tok_has(v3_tok_get(rc, "index"; params = ["last_used_at_from" => today - Day(2), "last_used_at_to" => today - Day(1)]), "used token")
        Juango.delete!(objects(APIToken))

        # test_filter_revoked
        create_api_token!(; user = root, name = "active token")
        rv, _ = create_api_token!(; user = root, name = "revoked token")
        revoke_api_token!(rv)
        r = v3_tok_get(rc, "index"; params = ["revoked" => "True"])
        @test v3_tok_has(r, "revoked token") && !v3_tok_has(r, "active token")
        r = v3_tok_get(rc, "index"; params = ["revoked" => "False"])
        @test v3_tok_has(r, "active token") && !v3_tok_has(r, "revoked token")
        Juango.delete!(objects(APIToken))

        # test_edit_scoped_to_manageable_tokens
        root_token, _ = create_api_token!(; user = root, name = "root token")
        cmgr = v3_tok_user("cmgr", "access_admin", "change_apitoken", "change_user")
        @test v3_tok_get(v3_tok_client(cmgr), "edit"; pk = root_token.id).status == 404
        own, _ = create_api_token!(; user = cmgr, name = "mgr token")
        r = post(v3_tok_client(cmgr), v3_tok_url("edit"; pk = own.id), Dict("name" => "renamed"))
        @test r.status == 302 && v3_tok_reload(own).name == "renamed"

        # test_revoke_confirmation_scoped_to_manageable_tokens
        dmgr = v3_tok_user("dmgr", "access_admin", "delete_apitoken", "change_user")
        @test v3_tok_get(v3_tok_client(dmgr), "delete"; pk = root_token.id).status == 404

        # test_history_and_usage_scoped_to_manageable_tokens
        ceditor = v3_tok_user("ceditor", "access_admin", "change_apitoken")
        editor_token, _ = create_api_token!(; user = ceditor, name = "editor token")
        for name in ("history", "history_results", "usage")
            for (who, tok, status) in ((cmgr, root_token, 404), (cmgr, own, 200), (cmgr, editor_token, 200), (ceditor, own, 404), (ceditor, editor_token, 200))
                s = v3_tok_get(v3_tok_client(who), name; pk = tok.id).status
                s == status || println("$name $(who.username) $(tok.name): $s")
                @test s == status
            end
        end

        # test_revoke_soft_deletes_and_logs
        token, _ = create_api_token!(; user = root, name = "deploy bot")
        r = post(v3_tok_client(root), v3_tok_url("delete"; pk = token.id), Dict{String,Any}())
        @test r.status == 302
        @test v3_tok_reload(token).revoked_at !== nothing
        @test "wagtail.apitoken.revoke" in v3_tok_actions(token)
        # (a revoked token no longer authenticates; the history lists the revoke)
        @test v3_tok_has(v3_tok_get(v3_tok_client(root), "history"; pk = token.id), "API token revoked")

        # (the Settings menu's item, for those with an APIToken permission)
        @test any(f -> f === JuangoCMS.api_tokens_menu_item, get_hooks("register_settings_menu_item"))
        item = JuangoCMS.api_tokens_menu_item(nothing)
        @test item.order == 602
    end
end

@testset "api_tokens command" begin
    cms_block(; fixture = false) do
        u = cms_user("cmduser")
        io = IOBuffer()
        api_tokens_command("create"; user = "cmduser", name = "ci", io = io)
        plaintext = strip(String(take!(io)))
        @test occursin(V3_TOK_RE, plaintext)
        t = only(collect(objects(APIToken)))
        @test t.user_id == u.id && t.name == "ci" && "wagtail.apitoken.create" in v3_tok_actions(t)
        api_tokens_command("create"; user = "cmduser", name = "json", json = true, io = io)
        d = Juango.JSON.parse(String(take!(io)))
        @test d["name"] == "json" && d["user"] == "cmduser" && startswith(d["token"], d["prefix"])
        api_tokens_command("list"; io = io)
        out = String(take!(io))
        @test occursin("ci", out) && occursin("json", out)
        @test_throws Juango.CommandError api_tokens_command("revoke"; user = "cmduser", io = io)      # (two match)
        api_tokens_command("revoke"; id = t.id, io = io)
        @test v3_tok_reload(t).revoked_at !== nothing
        api_tokens_command("list"; io = io)
        @test !occursin("\tci\t", String(take!(io)))
        api_tokens_command("list"; include_revoked = true, io = io)
        @test occursin("revoked", String(take!(io)))
        @test_throws Juango.CommandError api_tokens_command("create"; user = "nobody", name = "x", io = io)
        @test_throws Juango.CommandError api_tokens_command("revoke"; id = t.id, io = io)              # (already revoked)
    end
end
