# Django's admin action tests, ported (#528): tests/admin_views/test_actions.py (AdminActionsTest,
# AdminActionsPermissionTests, AdminDetailActionsTest), tests/modeladmin/test_actions.py and the SiteActionsTests of
# tests/admin_views/test_adminsite.py: selecting across pages, the selection counter, site-wide and conditional
# actions, and Django 6.1's change form actions.
# julia --project=test test/django_admin_actions.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment. Django's actions send mail; these note it in DACT_MAILS.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DactSubscriber
    name = CharField(max_length = 100)
    email = EmailField()
    Meta(table = "dact_subscriber")
end
Base.show(io::IO, s::DactSubscriber) = print(io, s.name)
@model struct DactExternalSubscriber
    name = CharField(max_length = 100)
    email = EmailField()
    action = CharField(max_length = 20, default = "subscribe")
    Meta(table = "dact_externalsubscriber", verbose_name = "external subscriber")
end
Base.show(io::IO, s::DactExternalSubscriber) = print(io, s.name)

redirect_stdout(devnull) do
    ms = [DactSubscriber, DactExternalSubscriber]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end
const DACT = "/admin/project"
const DACT_MAILS = String[]

# Django's admin_views/admin.py actions
dact_mail_admin = Admin.action((ma, req, qs) -> (push!(DACT_MAILS, "Greetings from a ModelAdmin action"); nothing); name = "mail_admin")
dact_external_mail = Admin.action((ma, req, qs) -> (push!(DACT_MAILS, "Greetings from a function action"); nothing);
                                  name = "external_mail", description = "External mail (Another awesome action)",
                                  location = [Admin.ActionLocation.CHANGE_LIST, Admin.ActionLocation.CHANGE_FORM])
dact_redirect_to = Admin.action((ma, req, qs) -> Juango.HttpResponseRedirect("/some-where-else/"); name = "redirect_to",
                                description = "Redirect to (Awesome action)")
dact_download = Admin.action((ma, req, qs) -> HttpResponse(count(qs) > 1 ? "This is the content of the file" :
                                                           "This is the content of the file written by $(first(qs).name)");
                             name = "download", description = "Download subscription", description_plural = "Download selected subscriptions",
                             location = (Admin.ActionLocation.CHANGE_LIST, Admin.ActionLocation.CHANGE_FORM))
dact_no_perm = Admin.action((ma, req, qs) -> HttpResponse("No permission to perform this action"; status = 403); name = "no_perm",
                            description = "No permission to run")
dact_custom_action = Admin.action((ma, req, qs) -> HttpResponse("OK"); name = "custom_action", permissions = [:custom],
                                  location = [Admin.ActionLocation.CHANGE_LIST, Admin.ActionLocation.CHANGE_FORM])
dact_change_view_only = Admin.action((ma, req, qs) -> HttpResponse("OK"); name = "change_view_only_action", description = "Change view",
                                     location = Admin.ActionLocation.CHANGE_FORM)
dact_no_decorator_action(ma, req, qs) = HttpResponse("OK")
dact_subscriber_admin(; kw...) = Admin.register!(DactSubscriber; actions = [dact_mail_admin], kw...)
dact_external_admin(; kw...) =
    Admin.register!(DactExternalSubscriber; actions = [dact_redirect_to, dact_external_mail, dact_download, dact_no_perm, dact_custom_action,
                                                       dact_change_view_only, Admin.action(dact_no_decorator_action; name = "no_decorator_action")],
                    # (Django's has_custom_permission: the model permission custom_externalsubscriber)
                    has_custom_permission = req -> Juango.has_perm(req.user, "project.custom_dactexternalsubscriber"), kw...)
dact_client(u) = (c = Client(); force_login!(c, get(User; id = u.id)); c)
function dact_user(name, codes...)
    u = create_user(name; password = "secret"); u.is_staff = true; save!(u)
    foreach(cd -> add!(u.user_permissions, get(Permission; codename = cd)), codes)
    u
end
dact_options(r) = [(m[1], m[2]) for m in eachmatch(r"<option value=\"([^\"]*)\">([^<]*)</option>", text(r))]
dact_cl(model) = "$DACT/$model/"
"Re-register a model of this file's admin for one block ."
function with_admin_of(f, T; kw...)
    key = Admin.admin_key(T)
    old = Admin.site.registry[key]
    Admin.register!(T; kw...)
    try
        f()
    finally
        Admin.site.registry[key] = old
    end
end


@testset "django admin_views: AdminActionsTest (#528)" begin
    port_block() do
        dact_subscriber_admin(); dact_external_admin()
        try
            c = dact_client(create_superuser("dact_super"; password = "secret"))
            s1 = create(DactExternalSubscriber; name = "John Doe", email = "john@example.org")
            s2 = create(DactSubscriber; name = "Max Mustermann", email = "max@example.org")
            sub, ext = dact_cl("dactsubscriber"), dact_cl("dactexternalsubscriber")
            # test_model_admin_custom_action
            empty!(DACT_MAILS)
            post(c, sub, Dict("_selected_action" => [string(s2.id)], "action" => "mail_admin", "index" => "0"))
            @test DACT_MAILS == ["Greetings from a ModelAdmin action"]
            # test_custom_function_mail_action
            empty!(DACT_MAILS)
            post(c, ext, Dict("_selected_action" => [string(s1.id)], "action" => "external_mail", "index" => "0"))
            @test DACT_MAILS == ["Greetings from a function action"]
            # test_custom_function_action_with_redirect
            r = post(c, ext, Dict("_selected_action" => [string(s1.id)], "action" => "redirect_to", "index" => "0"))
            @test r.status == 302 && getheader(r, "Location") == "/some-where-else/"
            # test_default_redirect (back to the same page, with its query string)
            r = post(c, ext * "?o=1", Dict("_selected_action" => [string(s1.id)], "action" => "external_mail", "index" => "0"))
            @test r.status == 302 && getheader(r, "Location") == ext * "?o=1"
            # test_custom_function_action_streaming_response (a response of the action's own)
            r = post(c, ext, Dict("_selected_action" => [string(s1.id)], "action" => "download", "index" => "0"))
            @test r.status == 200 && text(r) == "This is the content of the file written by John Doe"
            # test_custom_function_action_no_perm_response
            r = post(c, ext, Dict("_selected_action" => [string(s1.id)], "action" => "no_perm", "index" => "0"))
            @test r.status == 403 && text(r) == "No permission to perform this action"
            # test_actions_ordering (the site's "Delete selected" first, then the model's, by their plural descriptions)
            r = get(c, ext)
            @test occursin("<select name=\"action\" required>", text(r))
            @test dact_options(r) == [("delete_selected", "Delete selected external subscribers"), ("redirect_to", "Redirect to (Awesome action)"),
                                      ("external_mail", "External mail (Another awesome action)"), ("download", "Download selected subscriptions"),
                                      ("no_perm", "No permission to run"), ("custom_action", "Custom action"),
                                      ("no_decorator_action", "No decorator action")]
            # test_model_without_action (actions = nothing: no action bar, no checkboxes)
            with_admin_of(DactSubscriber; actions = nothing) do
                r = get(c, sub)
                @test r.context["action_form"] === nothing && !occursin("class=\"action-select\"", text(r)) && !occursin("action-toggle", text(r))
            end
            # test_action_column_class
            r = get(c, sub)
            @test r.context["action_form"] !== nothing && occursin("action-checkbox-column", text(r))
            # test_multiple_actions_form (the action of the bar whose button was pressed)
            empty!(DACT_MAILS)
            post(c, ext, Dict("_selected_action" => [string(s1.id)], "action" => ["external_mail", "delete_selected"], "index" => "0"))
            @test DACT_MAILS == ["Greetings from a function action"] && count(objects(DactExternalSubscriber)) == 1
            # test_user_message_on_none_selected
            r = post(c, sub, Dict("action" => "delete_selected", "index" => "0"))
            @test r.status == 302 && getheader(r, "Location") == sub
            @test occursin("Items must be selected in order to perform actions on them. No items have been changed.", text(get(c, sub)))
            @test count(objects(DactSubscriber)) == 1
            # test_user_message_on_no_action
            r = post(c, sub, Dict("_selected_action" => [string(s2.id)], "action" => "", "index" => "0"))
            @test r.status == 302 && getheader(r, "Location") == sub
            @test occursin("No action selected.", text(get(c, sub))) && count(objects(DactSubscriber)) == 1
            # test_selection_counter
            create(DactSubscriber; name = "Second", email = "second@example.org")
            @test occursin("0 of 2 selected", text(get(c, sub)))
            # (no counter with actions_selection_counter = false; the bar at the bottom too with actions_on_bottom, Django's
            # ModelAdmin.actions_on_top/actions_on_bottom/actions_selection_counter)
            with_admin_of(DactSubscriber; actions = [dact_mail_admin], actions_selection_counter = false, actions_on_bottom = true) do
                t = text(get(c, sub))
                @test !occursin("0 of 2 selected", t) && length(collect(eachmatch(r"<select name=\"action\"", t))) == 2
                @test occursin("name=\"index\" value=\"1\"", t)
            end
            with_admin_of(DactSubscriber; actions = [dact_mail_admin], actions_on_top = false) do
                @test !occursin("<select name=\"action\"", text(get(c, sub)))
            end
            # test_popup_actions
            @test get(c, sub).context["action_form"] !== nothing
            @test get(c, sub * "?_popup=1").context["action_form"] === nothing
        finally
            Admin.unregister!(DactSubscriber); Admin.unregister!(DactExternalSubscriber)
        end
    end
    # not translated: the mail backend (the actions note their mails), test_media_from_actions_form (Juango's action
    # bar isn't a form class with media), test_model_without_action_still_has_jquery (no jQuery), the popup response
    # tests (django_admin_custom.jl and django_admin_views.jl), the delete_selected tests (django_admin_views.jl)
end

@testset "django admin_views: select across all pages (#528)" begin
    port_block() do
        Admin.register!(DactSubscriber; list_per_page = 2, search_fields = [:name], actions = [dact_mail_admin])
        try
            c = dact_client(create_superuser("dact_super2"; password = "secret"))
            subs = [create(DactSubscriber; name = "Sub $i", email = "s$i@example.org") for i in 1:5]
            create(DactSubscriber; name = "Other", email = "o@example.org")
            url = dact_cl("dactsubscriber")
            # the counter counts this page's rows; "Select all 6 subscribers" (Django's selection_note_all, module_name)
            t = text(get(c, url))
            @test occursin("0 of 2 selected", t) && occursin("Select all 6 dact subscribers", t) && occursin("All 6 selected", t)
            @test occursin("name=\"select_across\" value=\"0\" class=\"select-across\"", t)
            # select_across = 1 runs the action on every object of the list, not only the checked ones of this page
            seen = Ref(0)
            with_admin_of(DactSubscriber; list_per_page = 2, search_fields = [:name],
                          actions = [Admin.action((ma, req, qs) -> (seen[] = count(qs); nothing); name = "count_them")]) do
                post(c, url, Dict("_selected_action" => [string(subs[1].id)], "action" => "count_them", "index" => "0", "select_across" => "1"))
                @test seen[] == 6
                # ... of the list as filtered and searched (Django's cl.get_queryset)
                post(c, url * "?q=Sub", Dict("_selected_action" => [string(subs[1].id)], "action" => "count_them", "index" => "0", "select_across" => "1"))
                @test seen[] == 5
                post(c, url, Dict("_selected_action" => [string(subs[1].id)], "action" => "count_them", "index" => "0", "select_across" => "0"))
                @test seen[] == 1
            end
            # "Delete selected" across pages: its confirmation lists (and posts) every object, then deletes them
            r = post(c, url * "?q=Sub", Dict("_selected_action" => [string(subs[1].id)], "action" => "delete_selected", "index" => "0", "select_across" => "1"))
            @test r.status == 200 && length(collect(eachmatch(r"name=\"_selected_action\"", text(r)))) == 5
            r = post(c, url * "?q=Sub", Dict("_selected_action" => [string(s.id) for s in subs], "action" => "delete_selected", "post" => "yes"))
            @test r.status == 302 && [s.name for s in objects(DactSubscriber)] == ["Other"]
        finally
            Admin.unregister!(DactSubscriber)
        end
    end
end

@testset "django admin_views: AdminActionsPermissionTests (#528)" begin
    port_block() do
        dact_subscriber_admin(); dact_external_admin()
        try
            s1 = create(DactExternalSubscriber; name = "John Doe", email = "john@example.org")
            s2 = create(DactSubscriber; name = "Max Mustermann", email = "max@example.org")
            u = dact_user("dact_user", "change_dactsubscriber")
            c = dact_client(u)
            sub = dact_cl("dactsubscriber")
            # test_model_admin_no_delete_permission (not offered: "No action selected.", not a 403)
            r = post(c, sub, Dict("_selected_action" => [string(s2.id)], "action" => "delete_selected"))
            @test r.status == 302 && getheader(r, "Location") == sub
            @test occursin("No action selected.", text(get(c, sub))) && count(objects(DactSubscriber)) == 1
            # test_minimum_permission (a view permission is enough for an action without permissions, on both pages)
            u2 = dact_user("dact_user2", "view_dactexternalsubscriber")
            c2 = dact_client(u2)
            for (url, data) in [(dact_cl("dactexternalsubscriber"), Dict("_selected_action" => [string(s1.id)], "action" => "external_mail")),
                                ("$DACT/dactexternalsubscriber/$(s1.id)/change/", Dict("_selected_action" => [string(s1.id)], "CHANGE_FORM-action" => "external_mail"))]
                empty!(DACT_MAILS)
                @test ("external_mail", "External mail (Another awesome action)") in dact_options(get(c2, url))
                r = post(c2, url, data)
                @test length(DACT_MAILS) == 1 && r.status == 302
            end
        finally
            Admin.unregister!(DactSubscriber); Admin.unregister!(DactExternalSubscriber)
        end
    end
end

@testset "django admin_views: AdminDetailActionsTest (change form actions, #528)" begin
    port_block() do
        dact_external_admin()
        try
            su = create_superuser("dact_super3"; password = "secret")
            user = dact_user("dact_user3", "view_dactexternalsubscriber", "add_dactexternalsubscriber", "change_dactexternalsubscriber",
                             "delete_dactexternalsubscriber")
            c = dact_client(user)
            s1 = create(DactExternalSubscriber; name = "John Doe", email = "john@example.org")
            change = "$DACT/dactexternalsubscriber/$(s1.id)/change/"
            # test_delete_action_not_available_by_default
            @test !any(o -> o[1] == "delete_selected", dact_options(get(c, change)))
            # test_singular_description_used_for_action_on_changeform
            r = get(c, change)
            @test ("download", "Download subscription") in dact_options(r) && !occursin("Download selected subscriptions", text(r))
            r = get(c, dact_cl("dactexternalsubscriber"))
            @test !occursin("Download subscription<", text(r)) && ("download", "Download selected subscriptions") in dact_options(r)
            # test_actions_filtered_by_permissions
            @test !(("custom_action", "Custom action") in dact_options(get(c, change)))
            @test ("custom_action", "Custom action") in dact_options(get(dact_client(su), change))
            # test_run_action_permissions (a custom permission: the ModelAdmin's has_custom_permission)
            data = Dict("CHANGE_FORM-action" => "custom_action", "_selected_action" => [string(s1.id)], "index" => "0")
            @test text(post(c, change, data)) != "OK"
            perm = create(Permission; name = "custom", codename = "custom_dactexternalsubscriber",
                          content_type = get_for_model(DactExternalSubscriber))
            add!(user.user_permissions, perm)
            c = dact_client(get(User; id = user.id))
            @test ("custom_action", "Custom action") in dact_options(get(c, change))
            r = post(c, change, data)
            @test r.status == 200 && text(r) == "OK"
            # test_action_changeform_cannot_target_different_objects
            other = create(DactExternalSubscriber; name = "Jane Austen", email = "jane@example.org")
            empty!(DACT_MAILS)
            for sel in [[string(other.id)], [string(s1.id), string(other.id)], String[]]
                r = post(c, change, Dict("CHANGE_FORM-action" => "external_mail", "_selected_action" => sel, "index" => "0"))
                @test r.status == 400
            end
            @test isempty(DACT_MAILS)
            # test_select_across_ignored (a change form's action runs on its own object only)
            r = post(c, change, Dict("CHANGE_FORM-action" => "download", "_selected_action" => [string(s1.id)], "index" => "0",
                                     "CHANGE_FORM-select_across" => "1"))
            @test r.status == 200 && text(r) == "This is the content of the file written by John Doe"
            # test_detail_action_ordering_and_template
            r = get(c, change)
            @test occursin("<select name=\"CHANGE_FORM-action\" required>", text(r))
            @test dact_options(r) == [("external_mail", "External mail (Another awesome action)"), ("download", "Download subscription"),
                                      ("custom_action", "Custom action"), ("change_view_only_action", "Change view")]
            @test assert_template_used(r, "admin/change_form_actions.html")
            # test_detail_actions_are_not_present_in_add_view
            r = get(c, "$DACT/dactexternalsubscriber/add/")
            @test !occursin("CHANGE_FORM-action", text(r)) && r.context["action_form"] === nothing
            # test_update_object_without_action_selected (a save button saves, whatever the action bar says)
            for button in ["_save", "_continue", "_addanother"]
                post(c, change, Dict("name" => button, "email" => "foo@bar.com", "action" => "test", button => "Save",
                                     "CHANGE_FORM-action" => "", "_selected_action" => [string(s1.id)]))
                o = refresh!(s1)
                @test o.name == button && o.email == "foo@bar.com" && o.action == "test"
            end
            # test_object_is_not_updated_when_action_selected
            s1.name = "John Doe"; s1.email = "john@example.org"; s1.action = "subscribe"; save!(s1)
            empty!(DACT_MAILS)
            post(c, change, Dict("name" => "Foo Bar", "email" => "foo@bar.com", "action" => "test", "CHANGE_FORM-action" => "external_mail",
                                 "_selected_action" => [string(s1.id)], "index" => "0"))
            @test DACT_MAILS == ["Greetings from a function action"]
            o = refresh!(s1)
            @test o.name == "John Doe" && o.email == "john@example.org" && o.action == "subscribe"
            # test_redirect_after_an_action
            r = post(c, change, Dict("CHANGE_FORM-action" => "external_mail", "_selected_action" => [string(s1.id)], "index" => "0"))
            @test r.status == 302 && getheader(r, "Location") == change
            # test_popup_change_form_has_no_actions
            r = get(c, change)
            @test r.context["action_form"] !== nothing && occursin("<input type=\"hidden\" name=\"_selected_action\" value=\"$(s1.id)\">", text(r))
            r = get(c, change * "?_popup=1")
            @test r.context["action_form"] === nothing && !occursin("name=\"_selected_action\"", text(r))
            # test_user_message_on_no_action
            r = post(c, change, Dict("CHANGE_FORM-action" => "", "_selected_action" => [string(s1.id)], "index" => "0"))
            @test r.status == 302 && getheader(r, "Location") == change
            @test occursin("No action selected.", text(get(c, change)))
            # test_dropdown_not_displayed_when_change_form_actions (a model without change form actions: no bar)
            Admin.register!(DactSubscriber)
            try
                s = create(DactSubscriber; name = "David Tennant", email = "d@example.org")
                r = get(dact_client(su), "$DACT/dactsubscriber/$(s.id)/change/")
                @test r.context["action_form"] === nothing && !occursin("class=\"actions", text(r))
            finally
                Admin.unregister!(DactSubscriber)
            end
            delete!(perm)
        finally
            Admin.unregister!(DactExternalSubscriber)
        end
    end
    # not translated: test_overridden_admin_action_methods (the deprecated get_actions signature)
end

@testset "django modeladmin: AdminActionsTests, admin_views: SiteActionsTests (#528)" begin
    port_block() do
        ct = get_for_model(DactSubscriber)
        custom = create(Permission; name = "custom", codename = "custom_dactsubscriber", content_type = ct)
        su = create_superuser("dact_super4"; password = "secret")
        users = Dict(p => dact_user("dact_$(p)user", "$(p)_dactsubscriber") for p in ("view", "add", "change", "delete", "custom"))
        req(u) = (r = Request("GET", "/"); r.user = get(User; id = u.id); r)
        # test_get_actions_respects_permissions
        for (perm, user, expected) in [(nothing, users["view"], ["custom_action"]), (:view, su, ["delete_selected", "custom_action"]),
                                       (:view, users["view"], ["custom_action"]), (:add, users["add"], ["custom_action"]),
                                       (:change, users["change"], ["custom_action"]), (:delete, users["delete"], ["delete_selected", "custom_action"]),
                                       (:custom, users["custom"], ["custom_action"])]
            st = Admin.AdminSite("dact_site")
            Admin.register!(DactSubscriber; site = st, has_custom_permission = r -> Juango.has_perm(r.user, "project.custom_dactsubscriber"),
                            actions = [Admin.action((ma, r, qs) -> nothing; name = "custom_action", permissions = perm === nothing ? nothing : [perm])])
            ma = Admin.get_model_admin(DactSubscriber; site = st)
            @test [a.name for a in Admin.get_actions(ma, req(user))] == expected
        end
        # (the get_actions hook narrows them per request, as a Django get_actions override)
        st = Admin.AdminSite("dact_site")
        Admin.register!(DactSubscriber; site = st, get_actions = (r, acts, loc) -> filter(a -> a.name != "delete_selected" || r.user.username != "dact_super4", acts))
        ma = Admin.get_model_admin(DactSubscriber; site = st)
        @test [a.name for a in Admin.get_actions(ma, req(users["delete"]))] == ["delete_selected"]
        @test isempty(Admin.get_actions(ma, req(su)))
        # test_actions_inheritance (`actions = nothing`: none at all; the site's still are the base ones)
        Admin.register!(DactSubscriber; site = st, actions = [Admin.action((ma, r, qs) -> nothing; name = "custom_action")])
        @test [a.name for a in Admin.base_actions(Admin.get_model_admin(DactSubscriber; site = st))] == ["delete_selected", "custom_action"]
        Admin.register!(DactSubscriber; site = st, actions = nothing)
        ma = Admin.get_model_admin(DactSubscriber; site = st)
        @test [a.name for a in Admin.base_actions(ma)] == ["delete_selected"] && isempty(Admin.get_actions(ma, req(su)))
        # test_global_actions_description
        st = Admin.AdminSite("dact_site")
        Admin.add_action!(st, Admin.action((ma, r, qs) -> nothing; name = "global_action_1", description = "Site-wide admin action 1."))
        global_action_2(ma, r, qs) = nothing
        Admin.add_action!(st, global_action_2)
        Admin.register!(DactSubscriber; site = st)
        @test [a.description for a in Admin.base_actions(Admin.get_model_admin(DactSubscriber; site = st))] ==
              ["Delete selected %(verbose_name_plural)s", "Site-wide admin action 1.", "Global action 2"]
        # test_actions_replace_global_action (a model's action of the same name replaces the site's; a name brings in the site's)
        st = Admin.AdminSite("dact_site")
        Admin.add_action!(st, Admin.action((ma, r, qs) -> nothing; name = "x", description = "Site-wide admin action 1."); name = "custom_action_1")
        Admin.add_action!(st, Admin.action((ma, r, qs) -> nothing; name = "y", description = "Site-wide admin action 2."); name = "custom_action_2")
        Admin.register!(DactSubscriber; site = st, actions = [Admin.action((ma, r, qs) -> nothing; name = "custom_action_1", description = "Local admin action 1."),
                                                              Admin.action((ma, r, qs) -> nothing; name = "custom_action_2", description = "Local admin action 2.")])
        ma = Admin.get_model_admin(DactSubscriber; site = st)
        @test isempty(Admin.check_admin(ma))
        @test [a.description for a in Admin.base_actions(ma) if startswith(a.name, "custom_action")] == ["Local admin action 1.", "Local admin action 2."]
        # SiteActionsTests: test_add_action, test_disable_action, test_get_action
        st = Admin.AdminSite("dact_site")
        test_action(ma, r, qs) = nothing
        Admin.add_action!(st, test_action)
        @test Admin.get_action(st, "test_action").func === test_action
        @test Admin.get_action(st, "delete_selected").func === Admin.delete_selected
        Admin.disable_action!(st, "delete_selected")
        @test !any(a -> a.name == "delete_selected", st.actions)
        @test_throws KeyError Admin.disable_action!(st, "delete_selected")
        @test Admin.get_action(st, "delete_selected").func === Admin.delete_selected          # (a disabled one too)
        # (disabled site-wide; a ModelAdmin that names it has it, Django's "Disabling a site-wide action")
        Admin.register!(DactSubscriber; site = st)
        @test [a.name for a in Admin.base_actions(Admin.get_model_admin(DactSubscriber; site = st))] == ["test_action"]
        Admin.register!(DactSubscriber; site = st, actions = ["delete_selected"])
        @test [a.name for a in Admin.base_actions(Admin.get_model_admin(DactSubscriber; site = st))] == ["test_action", "delete_selected"]
        # (the default site: a site-wide action shows on every change list)
        Admin.register!(DactSubscriber)
        Admin.add_action!(Admin.action((ma, r, qs) -> nothing; name = "everywhere", description = "Everywhere %(verbose_name)s"))
        try
            c = dact_client(su)
            @test ("everywhere", "Everywhere dact subscriber") in dact_options(get(c, dact_cl("dactsubscriber")))
        finally
            Admin.disable_action!("everywhere"); delete!(Admin.site.global_actions, "everywhere")
            Admin.unregister!(DactSubscriber)
        end
        delete!(filter(through(User, :user_permissions); permission = custom))
        delete!(custom)
    end
end

let us = filter(User; username__startswith = "dact_")
    delete!(filter(through(User, :user_permissions); user__in = us))
    delete!(filter(through(User, :groups); user__in = us))
    delete!(us)
end
