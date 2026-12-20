# Django's admin customisation, ported: templates a project overrides (#524: AdminCustomTemplateTests and the
# extended-bodyclass tests of admin_views, the per-model `admin/<app>/<model>/` templates of admin_views'
# test_templatetags, base.html's blocks) and the views and hooks it overrides (#525).
# julia --project=test test/django_admin_custom.jl   (see setup.jl)
#
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DtoSection
    name = CharField(max_length = 100)
    Meta(table = "dto_section")
end
Base.show(io::IO, s::DtoSection) = print(io, s.name)
@model struct DtoArticle
    section = ForeignKey(DtoSection, on_delete = :CASCADE, null = true, blank = true)
    content = TextField()
    title = CharField(max_length = 100, blank = true, default = "")
    Meta(table = "dto_article")
end
Base.show(io::IO, a::DtoArticle) = print(io, isempty(a.title) ? "article" : a.title)
@model struct DtoCustomArticle
    content = TextField()
    Meta(table = "dto_customarticle")
end
Base.show(io::IO, a::DtoCustomArticle) = print(io, "custom article")

redirect_stdout(devnull) do
    ms = [DtoSection, DtoArticle, DtoCustomArticle]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end
const DTO = "/admin/project"
dto_super(name) = (u = create_superuser(name; password = "secret"); c = Client(); force_login!(c, get(User; id = u.id)); c)
"Run `f()` with a folder of templates (name => source) ahead of the others, as a project's own templates."
function dto_templates(f, files)
    tpl = mktempdir()
    for (name, body) in files
        mkpath(dirname(joinpath(tpl, name)))
        write(joinpath(tpl, name), body)
    end
    try
        override_settings(f; TEMPLATE_DIRS = vcat([tpl], collect(settings.TEMPLATE_DIRS)))
    finally
        rm(tpl; recursive = true)
    end
end

# Django's admin_views/templates/custom_admin/*.html
const DTO_CUSTOM_ADMIN = Dict(
    "custom_admin/change_list.html" => """{% extends "admin/change_list.html" %}{% block extrahead %}{{ block.super }}<script>var hello = '{{ extra_var }}';</script>{% endblock %}""",
    "custom_admin/change_form.html" => """{% extends "admin/change_form.html" %}{% block extrahead %}{{ block.super }}<script>var hello = '{{ extra_var }}';</script>{% endblock %}""",
    "custom_admin/add_form.html" => """{% extends "admin/change_form.html" %}{% block extrahead %}{{ block.super }}<script>var hello = '{{ extra_var }}';</script>{% endblock %}""",
    "custom_admin/delete_confirmation.html" => """{% extends "admin/delete_confirmation.html" %}{% block extrahead %}{{ block.super }}<script>var hello = '{{ extra_var }}';</script>{% endblock %}""",
    "custom_admin/delete_selected_confirmation.html" => """{% extends "admin/delete_selected_confirmation.html" %}""",
    "custom_admin/object_history.html" => """{% extends "admin/object_history.html" %}{% block extrahead %}{{ block.super }}<script>var hello = '{{ extra_var }}';</script>{% endblock %}""",
    "custom_admin/popup_response.html" => """{% extends "admin/popup_response.html" %}""")
dto_custom_article_admin(; kw...) =
    Admin.register!(DtoCustomArticle; change_list_template = "custom_admin/change_list.html", change_form_template = "custom_admin/change_form.html",
                    add_form_template = "custom_admin/add_form.html", object_history_template = "custom_admin/object_history.html",
                    delete_confirmation_template = "custom_admin/delete_confirmation.html",
                    delete_selected_confirmation_template = "custom_admin/delete_selected_confirmation.html",
                    popup_response_template = "custom_admin/popup_response.html", kw...)

@testset "django admin_views: AdminCustomTemplateTests (ModelAdmin template options, #524)" begin
    port_block() do
        dto_custom_article_admin()
        try
            dto_templates(DTO_CUSTOM_ADMIN) do
                c = dto_super("dto_super1")
                # test_custom_model_admin_templates
                r = get(c, "$DTO/dtocustomarticle/")
                @test r.status == 200 && assert_template_used(r, "custom_admin/change_list.html")
                r = get(c, "$DTO/dtocustomarticle/add/")
                @test assert_template_used(r, "custom_admin/add_form.html") && assert_template_not_used(r, "custom_admin/change_form.html")
                r = post(c, "$DTO/dtocustomarticle/add/", Dict("content" => "<p>great article</p>"))
                @test r.status == 302 && getheader(r, "Location") == "$DTO/dtocustomarticle/"
                @test count(objects(DtoCustomArticle)) == 1
                pk = first(objects(DtoCustomArticle)).id
                @test assert_template_used(get(c, "$DTO/dtocustomarticle/$pk/change/"), "custom_admin/change_form.html")
                @test assert_template_used(get(c, "$DTO/dtocustomarticle/$pk/delete/"), "custom_admin/delete_confirmation.html")
                r = post(c, "$DTO/dtocustomarticle/", Dict("index" => "0", "action" => "delete_selected", "_selected_action" => string(pk)))
                @test assert_template_used(r, "custom_admin/delete_selected_confirmation.html")
                @test assert_template_used(get(c, "$DTO/dtocustomarticle/$pk/history/"), "custom_admin/object_history.html")
                # (a custom popup response template, ModelAdmin.popup_response_template)
                r = post(c, "$DTO/dtocustomarticle/add/?_popup=1", Dict("content" => "<p>great article</p>", "_popup" => "1"))
                @test r.status == 200 && assert_template_used(r, "custom_admin/popup_response.html")
            end
        finally
            Admin.unregister!(DtoCustomArticle)
        end
        # (without the options: the admin's own templates, and the delete-selected page is its own)
        Admin.register!(DtoArticle)
        try
            c = dto_super("dto_super2")
            a = create(DtoArticle; content = "x")
            @test assert_template_used(get(c, "$DTO/dtoarticle/"), "admin/change_list.html")
            r = post(c, "$DTO/dtoarticle/", Dict("index" => "0", "action" => "delete_selected", "_selected_action" => string(a.id)))
            @test assert_template_used(r, "admin/delete_selected_confirmation.html")
        finally
            Admin.unregister!(DtoArticle)
        end
    end
end

@testset "django admin_views: extended bodyclass and extrabody (AdminCustomTemplateTests, #524)" begin
    port_block() do
        Admin.register!(DtoSection); Admin.register!(DtoArticle)
        try
            # Django's admin_views/templates/admin/base_site.html
            dto_templates(["admin/base_site.html" => """{% extends "admin/base.html" %}
                {% block bodyclass %}bodyclass_consistency_check{% endblock %}
                {% block extrabody %}extrabody_check{% endblock extrabody %}"""]) do
                c = dto_super("dto_super3")
                a = create(DtoArticle; content = "x")
                for u in ("/admin/",                          # test_extended_bodyclass_template_index
                          "$DTO/dtosection/add/",             # test_extended_bodyclass_template_change_form
                          "$DTO/dtosection/",                 # test_extended_bodyclass_change_list
                          "$DTO/dtoarticle/$(a.id)/delete/")  # test_extended_bodyclass_template_delete_confirmation
                    t = text(get(c, u))
                    @test occursin("bodyclass_consistency_check ", t) && occursin("extrabody_check", t)
                end
                # test_extended_bodyclass_template_delete_selected_confirmation
                t = text(post(c, "$DTO/dtoarticle/", Dict("index" => "0", "action" => "delete_selected", "_selected_action" => string(a.id))))
                @test occursin("bodyclass_consistency_check ", t)
                # test_extended_bodyclass_template_login
                @test occursin("bodyclass_consistency_check ", text(get(Client(), "/admin/login/?next=/admin/")))
            end
        finally
            Admin.unregister!(DtoSection); Admin.unregister!(DtoArticle)
        end
    end
end

@testset "per-model and per-app admin templates (Django's admin/<app>/<model>/..., #524)" begin
    port_block() do
        Admin.register!(DtoSection); Admin.register!(DtoArticle; actions = [Admin.export_csv])
        try
            # (as admin_views/templates/admin/admin_views/article/*.html: each extends the admin's and adds to a block)
            dto_templates(["admin/project/dtoarticle/change_form.html" =>
                               """{% extends "admin/change_form.html" %}{% block form_top %}<p id="per-model-form">per model</p>{% endblock %}""",
                           "admin/project/dtoarticle/submit_line.html" =>
                               """{% extends "admin/submit_line.html" %}{% block submit-row %}<input type="submit" value="Publish" name="_publish">{{ block.super }}{% endblock %}""",
                           "admin/project/dtoarticle/change_form_object_tools.html" =>
                               """{% extends "admin/change_form_object_tools.html" %}{% block object-tools-items %}<li><a href="#" id="change-form-export">Export</a></li>{{ block.super }}{% endblock %}""",
                           "admin/project/dtoarticle/change_list_object_tools.html" =>
                               """{% extends "admin/change_list_object_tools.html" %}{% block object-tools-items %}<li><a href="#" id="change-list-export">Export</a></li>{{ block.super }}{% endblock %}""",
                           "admin/project/change_list.html" =>
                               """{% extends "admin/change_list.html" %}{% block pretitle %}<p id="per-app-list">per app</p>{% endblock %}""",
                           "admin/project/dtoarticle/delete_confirmation.html" =>
                               """{% extends "admin/delete_confirmation.html" %}{% block pretitle %}<p id="per-model-delete">x</p>{% endblock %}""",
                           "admin/project/dtoarticle/delete_selected_confirmation.html" =>
                               """{% extends "admin/delete_selected_confirmation.html" %}{% block pretitle %}<p id="per-model-delete-selected">x</p>{% endblock %}""",
                           "admin/project/dtoarticle/object_history.html" =>
                               """{% extends "admin/object_history.html" %}{% block pretitle %}<p id="per-model-history">x</p>{% endblock %}"""]) do
                c = dto_super("dto_super4")
                a = create(DtoArticle; content = "x")
                s = create(DtoSection; name = "News")
                # test_override_change_form_template_tags: the form, its submit row and object tools, per model
                r = get(c, "$DTO/dtoarticle/$(a.id)/change/")
                t = text(r)
                @test assert_template_used(r, "admin/project/dtoarticle/change_form.html") && assert_template_used(r, "admin/change_form.html")
                @test occursin("id=\"per-model-form\"", t)
                @test occursin("name=\"_publish\"", t) && occursin("name=\"_save\"", t)                 # (block.super: the admin's buttons too)
                @test occursin("id=\"change-form-export\"", t) && occursin("/history/", t)
                t = text(get(c, "$DTO/dtosection/$(s.id)/change/"))
                @test !occursin("per-model-form", t) && !occursin("_publish", t) && !occursin("change-form-export", t)
                # test_override_change_list_template_tags; and an app's own change list for all its models
                t = text(get(c, "$DTO/dtoarticle/"))
                @test occursin("id=\"change-list-export\"", t) && occursin("id=\"per-app-list\"", t) && occursin("/dtoarticle/add/", t)
                t = text(get(c, "$DTO/dtosection/"))
                @test occursin("id=\"per-app-list\"", t) && !occursin("change-list-export", t)
                @test occursin("per-model-delete", text(get(c, "$DTO/dtoarticle/$(a.id)/delete/")))
                @test !occursin("per-model-delete", text(get(c, "$DTO/dtosection/$(s.id)/delete/")))
                @test occursin("per-model-history", text(get(c, "$DTO/dtoarticle/$(a.id)/history/")))
                t = text(post(c, "$DTO/dtoarticle/", Dict("index" => "0", "action" => "delete_selected", "_selected_action" => string(a.id))))
                @test occursin("per-model-delete-selected", t)
            end
        finally
            Admin.unregister!(DtoSection); Admin.unregister!(DtoArticle)
        end
    end
end

@testset "InlineModelAdmin.template (#524)" begin
    port_block() do
        Admin.register!(DtoSection; inlines = [Admin.TabularInline(DtoArticle; template = "dto/inline.html", fields = [:content])])
        try
            dto_templates(["dto/inline.html" => """<div id="custom-inline">{{ inline.verbose_name_plural }}{{ inline.management_form }}</div>"""]) do
                c = dto_super("dto_super5")
                r = get(c, "$DTO/dtosection/add/")
                t = text(r)
                @test assert_template_used(r, "dto/inline.html") && assert_template_not_used(r, "admin/inline_group.html")
                @test occursin("<div id=\"custom-inline\">dto articles", t) && occursin("dtoarticle_set-TOTAL_FORMS", t)
            end
        finally
            Admin.unregister!(DtoSection)
        end
        @test_throws ArgumentError Admin.TabularInline(DtoArticle; templat = "x.html")
    end
end

@testset "base.html's blocks and admin/base_site.html (#524)" begin
    port_block() do
        Admin.register!(DtoSection)
        try
            c = dto_super("dto_super6")
            s = create(DtoSection; name = "News")
            # the admin's own: the site's header in base_site.html's branding, the page's title, the body's classes
            r = get(c, "/admin/")
            t = text(r)
            @test assert_template_used(r, "admin/base_site.html") && assert_template_used(r, "admin/base.html")
            @test occursin("<div id=\"branding\"><h1 id=\"site-name\"><a href=\"/admin/\">", t)
            @test occursin("class=\" dashboard\"", t) && occursin("<h1 class=\"page\">Site administration</h1>", t)
            @test occursin("<meta name=\"robots\" content=\"NONE,NOARCHIVE\">", t)
            t = text(get(c, "$DTO/dtosection/$(s.id)/change/"))
            @test occursin("class=\" app-project model-dtosection change-form\"", t)
            @test occursin("<ul class=\"object-tools\">", t) && occursin("historylink", t)
            # a project's base_site.html: branding, styles, links, a global navigation and a footer of its own
            dto_templates(["admin/base_site.html" => """{% extends "admin/base.html" %}
                {% block title %}{{ title }} | My site{% endblock %}
                {% block branding %}<h1 id="site-name">My brand</h1>{% endblock %}
                {% block extrastyle %}<style id="extra-style"></style>{% endblock %}
                {% block userlinks %}<a id="mine" href="/mine/">Mine</a> / {{ block.super }}{% endblock %}
                {% block nav-global %}<nav id="nav-global">G</nav>{% endblock %}
                {% block footer %}<p id="foot">Footer text</p>{% endblock %}"""]) do
                t = text(get(c, "$DTO/dtosection/"))
                @test occursin("My brand", t) && !occursin("administration</a></h1>", t)
                @test occursin("<title>Select dto section to change | My site</title>", t)
                @test occursin("id=\"extra-style\"", t) && occursin("id=\"nav-global\"", t) && occursin("<p id=\"foot\">Footer text</p>", t)
                @test occursin("id=\"mine\"", t) && occursin("Log out", t)
            end
            # usertools emptied: no links; welcome-msg replaced
            dto_templates(["admin/base_site.html" => """{% extends "admin/base.html" %}{% block usertools %}{% endblock %}"""]) do
                @test !occursin("Log out", text(get(c, "/admin/")))
            end
            dto_templates(["admin/base_site.html" => """{% extends "admin/base.html" %}{% block welcome-msg %}Hi there.{% endblock %}"""]) do
                t = text(get(c, "/admin/"))
                @test occursin("Hi there.", t) && !occursin("Welcome,", t) && occursin("Log out", t)
            end
            # a project's base_site.html extending the admin's own (a template extending its own name)
            dto_templates(["admin/base_site.html" => """{% extends "admin/base_site.html" %}{% block branding %}{{ block.super }}<span id="env">STAGING</span>{% endblock %}"""]) do
                t = text(get(c, "/admin/"))
                @test occursin("<span id=\"env\">STAGING</span>", t) && occursin("id=\"site-name\"", t)
            end
        finally
            Admin.unregister!(DtoSection)
        end
    end
end

@testset "django admin_views: view overrides with extra_context (#525)" begin
    port_block() do
        hello = Dict("extra_var" => "Hello!")
        # CustomArticleAdmin.changelist_view: super().changelist_view(request, extra_context={"extra_var": "Hello!"}); and the others
        dto_custom_article_admin(changelist_view = (req, ma) -> Admin.changelist_view(req, ma; extra_context = hello),
                                 add_view = (req, ma) -> Admin.add_view(req, ma; extra_context = hello),
                                 change_view = (req, ma, id) -> Admin.change_view(req, ma, id; extra_context = hello, form_url = "/custom/post/"),
                                 delete_view = (req, ma, id) -> Admin.delete_view(req, ma, id; extra_context = hello),
                                 history_view = (req, ma, id) -> Admin.history_view(req, ma, id; extra_context = hello))
        try
            dto_templates(DTO_CUSTOM_ADMIN) do
                c = dto_super("dto_super7")
                @test occursin("var hello = 'Hello!';", text(get(c, "$DTO/dtocustomarticle/")))     # test_custom_model_admin_templates
                @test occursin("var hello = 'Hello!';", text(get(c, "$DTO/dtocustomarticle/add/")))
                a = create(DtoCustomArticle; content = "x")
                t = text(get(c, "$DTO/dtocustomarticle/$(a.id)/change/"))
                @test occursin("var hello = 'Hello!';", t) && occursin("action=\"/custom/post/\"", t)   # (form_url: the form's action)
                @test occursin("var hello = 'Hello!';", text(get(c, "$DTO/dtocustomarticle/$(a.id)/delete/")))
                @test occursin("var hello = 'Hello!';", text(get(c, "$DTO/dtocustomarticle/$(a.id)/history/")))
            end
        finally
            Admin.unregister!(DtoCustomArticle)
        end
        # test_change_view_with_show_delete_extra_context (UndeletableObjectAdmin: extra_context["show_delete"] = False)
        Admin.register!(DtoSection; change_view = (req, ma, id) -> Admin.change_view(req, ma, id; extra_context = Dict("show_delete" => false)))
        try
            c = dto_super("dto_super8")
            s = create(DtoSection; name = "foo")
            t = text(get(c, "$DTO/dtosection/$(s.id)/change/"))
            @test !occursin("class=\"deletelink\"", t) && occursin("name=\"_save\"", t)      # (the stylesheet names the class)
            # (and it still saves: the hook's view is the change view)
            r = post(c, "$DTO/dtosection/$(s.id)/change/", Dict("name" => "bar"))
            @test r.status == 302 && get(DtoSection; id = s.id).name == "bar"
        finally
            Admin.unregister!(DtoSection)
        end
        # (the other buttons, as Django's submit_row: show_save, show_save_and_continue, show_save_and_add_another)
        Admin.register!(DtoSection; add_view = (req, ma) -> Admin.add_view(req, ma; extra_context = (show_save_and_continue = false, show_save_and_add_another = false)))
        try
            t = text(get(dto_super("dto_super9"), "$DTO/dtosection/add/"))
            @test occursin("name=\"_save\"", t) && !occursin("_continue", t) && !occursin("_addanother", t)
        finally
            Admin.unregister!(DtoSection)
        end
        # (a hook may answer with a response of its own)
        Admin.register!(DtoSection; changelist_view = (req, ma) -> HttpResponse("mine"))
        try
            @test text(get(dto_super("dto_super10"), "$DTO/dtosection/")) == "mine"
        finally
            Admin.unregister!(DtoSection)
        end
    end
end

@testset "django admin_views: SiteEachContextTest, AdminSite options (#525)" begin
    port_block() do
        Admin.register!(DtoSection)
        try
            u = create_superuser("dto_super11"; password = "secret")
            req = Juango.Request("GET", "/admin/"); req.user = get(User; id = u.id)
            ctx = Admin.each_context(req)
            # test_each_context
            @test ctx["site_header"] == settings.SITE_NAME * " administration" && ctx["site_title"] == settings.SITE_NAME * " site admin"
            @test ctx["site_url"] == "/" && ctx["has_permission"] === true
            # test_each_context_site_url_with_script_name
            override_settings(FORCE_SCRIPT_NAME = "/my-script-name") do
                @test Admin.each_context(req)["site_url"] == "/my-script-name/"
            end
            # test_available_apps: the apps by name, each model with its perms and URLs
            apps = ctx["available_apps"]
            auth = only(a for a in apps if a["app_label"] == "auth")
            @test auth["app_url"] == "/admin/auth/" && auth["has_module_perms"] === true
            user = only(m for m in auth["models"] if m["object_name"] == "User")
            @test user["model"] === User && user["name"] == "Users"
            @test user["perms"]["add"] === true && user["perms"]["change"] === true && user["perms"]["delete"] === true
            @test user["admin_url"] == "/admin/auth/user/" && user["add_url"] == "/admin/auth/user/add/"
            proj = only(a for a in apps if a["app_label"] == "project")
            @test any(m -> m["model"] === DtoSection, proj["models"])
            @test issorted([lowercase(a["name"]) for a in apps])
            # (an anonymous user: no permission, nothing listed)
            anon = Juango.Request("GET", "/admin/")
            @test Admin.each_context(anon)["has_permission"] === false && isempty(Admin.each_context(anon)["available_apps"])

            c = dto_super("dto_super12")
            s = create(DtoSection; name = "News")
            # site_url: the "View site" link, none with nothing
            @test occursin("<a href=\"/\">View site</a>", text(get(c, "/admin/")))
            Admin.site.site_url = "/home/"
            try
                @test occursin("<a href=\"/home/\">View site</a>", text(get(c, "/admin/")))
                Admin.site.site_url = nothing
                @test !occursin("View site", text(get(c, "/admin/")))
            finally
                Admin.site.site_url = "/"
            end
            # AdminSidebarTests: the sidebar on a model's pages, not on the index or the login page, the current model marked
            t = text(get(c, "$DTO/dtosection/"))
            @test occursin("<nav class=\"sticky\" id=\"nav-sidebar\"", t)                              # test_sidebar_aria_current_page
            @test occursin("<a href=\"$DTO/dtosection/\" aria-current=\"page\">Dto sections</a>", t)
            @test occursin("<tr class=\"model-dtosection current-model\">", t)
            @test occursin("<a href=\"/admin/auth/user/\">Users</a>", t)
            t = text(get(c, "/admin/"))
            @test occursin("<div class=\"main\" id=\"main\">", t) && !occursin("id=\"nav-sidebar\"", t)   # test_sidebar_not_on_index
            @test !occursin("id=\"nav-sidebar\"", text(get(Client(), "/admin/login/")))                   # test_sidebar_unauthenticated
            Admin.site.enable_nav_sidebar = false
            try
                @test !occursin("id=\"nav-sidebar\"", text(get(c, "$DTO/dtosection/")))                   # test_sidebar_disabled
            finally
                Admin.site.enable_nav_sidebar = true
            end
            # each_context: more variables on every page; get_app_list: what the index and sidebar list
            dto_templates(["admin/base_site.html" => """{% extends "admin/base.html" %}{% block footer %}<p id="foot">{{ greeting }}</p>{% endblock %}"""]) do
                Admin.site.each_context = req -> Dict("greeting" => "Hi " * req.user.username)
                try
                    @test occursin("<p id=\"foot\">Hi dto_super12</p>", text(get(c, "$DTO/dtosection/")))
                finally
                    Admin.site.each_context = nothing
                end
            end
            Admin.site.get_app_list = (req, app_label) -> [a for a in Admin.default_app_list(req, app_label) if a["app_label"] != "auth"]
            try
                t = text(get(c, "/admin/"))
                @test !occursin("/admin/auth/user/", t) && occursin("$DTO/dtosection/", t)
                @test get(c, "/admin/auth/").status == 404
            finally
                Admin.site.get_app_list = nothing
            end
            # get_log_entries: the recent actions come from it
            post(c, "$DTO/dtosection/$(s.id)/change/", Dict("name" => "Newer"))
            @test occursin("Newer", text(get(c, "/admin/")))
            Admin.site.get_log_entries = req -> filter(Juango.LogEntry; object_id = "-1")
            try
                @test !occursin("Newer", text(get(c, "/admin/")))
            finally
                Admin.site.get_log_entries = nothing
            end
            # empty_value_display: the site's, unless the ModelAdmin's
            create(DtoArticle; content = "x")
            Admin.register!(DtoArticle; list_display = [:content, :section])
            Admin.site.empty_value_display = "(none)"
            try
                @test occursin("(none)", text(get(c, "$DTO/dtoarticle/")))
                Admin.register!(DtoArticle; list_display = [:content, :section], empty_value_display = "~")
                t = text(get(c, "$DTO/dtoarticle/"))
                @test occursin(">~<", t) && !occursin("(none)", t)
            finally
                Admin.site.empty_value_display = "-"
                Admin.unregister!(DtoArticle)
            end
            # password_change_form: the site's "Change password" page's form
            Admin.site.password_change_form = data -> (f = Juango.PasswordChangeForm(data); f.fields[1].label = "dto-custom-form"; f)
            try
                @test occursin("dto-custom-form", text(get(c, "/admin/password_change/")))
            finally
                Admin.site.password_change_form = nothing
            end
            # final_catch_all_view (AdminSiteFinalCatchAllPatternTests): a visitor is sent to log in, staff get a 404,
            # and a missing slash is added (URLs no admin pattern has: <app>/<model>/ is any two names)
            anonc = Client()
            r = get(anonc, "/admin/unknown/url/x/y/")
            @test r.status == 302 && startswith(getheader(r, "Location"), "/admin/login/")           # test_unknown_url_redirects_login_if_not_authenticated
            r = get(anonc, "$DTO/dtosection/add")
            @test r.status == 302 && startswith(getheader(r, "Location"), "/admin/login/")           # test_missing_slash_append_slash_true_non_staff_user
            @test get(c, "/admin/unknown/url/x/y/").status == 404                                       # test_unknown_url_404_if_authenticated
            r = get(c, "$DTO/dtosection/add")
            @test r.status == 301 && getheader(r, "Location") == "$DTO/dtosection/add/"            # test_missing_slash_append_slash_true
            r = get(c, "$DTO/dtosection/add?id=1")
            @test r.status == 301 && getheader(r, "Location") == "$DTO/dtosection/add/?id=1"       # test_missing_slash_append_slash_true_query_string
            @test get(c, "$DTO/dtosection/add/nope").status == 404                                 # test_..._unknown_url
            override_settings(APPEND_SLASH = false) do
                @test get(c, "$DTO/dtosection/add").status == 404                                  # test_missing_slash_append_slash_false
            end
            site2 = Admin.AdminSite("dto_admin2"; final_catch_all_view = false)
            Admin.register!(DtoSection; site = site2)
            override_settings(ROOT_URLCONF = vcat(Any[path("dto_admin2/", Admin.urls(site2))], settings.ROOT_URLCONF)) do
                @test get(anonc, "/dto_admin2/unknown/url/x/y/").status == 404                          # test_unknown_url_without_final_catch_all_view
                @test get(c, "/dto_admin2/project/dtosection/").status == 200
            end
            Admin.unregister!(DtoSection; site = site2)
        finally
            Admin.unregister!(DtoSection)
        end
    end
end

@testset "ModelAdmin hooks (#525)" begin
    port_block() do
        c = dto_super("dto_super13")
        sec = create(DtoSection; name = "News")
        for i in 1:3
            create(DtoArticle; content = "c$i", title = "t$i", section = sec)
        end
        # has_module_permission: off the index (and the sidebar)
        Admin.register!(DtoSection; has_module_permission = req -> false)
        Admin.register!(DtoArticle; list_display = [:title, :content, :section],
                        get_list_display_links = (req, cols) -> [:content],
                        get_sortable_by = req -> [:content],
                        get_paginator = (req, qs, per) -> Juango.Paginator(qs, 2),
                        get_list_select_related = req -> [:section],
                        get_changeform_initial_data = req -> Dict(:title => "From the hook"))
        try
            t = text(get(c, "/admin/"))
            @test !occursin("$DTO/dtosection/", t) && occursin("$DTO/dtoarticle/", t)
            @test get(c, "$DTO/dtosection/").status == 200          # (only the index: the pages are the permissions')
            t = text(get(c, "$DTO/dtoarticle/"))
            # get_list_display_links: the content column links, not the title
            @test occursin(r"<th><a href=\"[^\"]*/change/[^\"]*\">c\d</a></th>", t) && !occursin(r"<a href=\"[^\"]*/change/[^\"]*\">t\d</a>", t)
            # get_sortable_by: only the content header sorts
            @test occursin("?o=2", t) && !occursin("?o=1\"", t)
            # get_paginator: 2 to a page
            @test occursin("Page 1 of 2", t)
            # get_changeform_initial_data
            @test occursin("value=\"From the hook\"", text(get(c, "$DTO/dtoarticle/add/")))
        finally
            Admin.unregister!(DtoSection); Admin.unregister!(DtoArticle)
        end
        # paginator: a paginator of its own
        Admin.register!(DtoArticle; paginator = (qs, per) -> Juango.Paginator(qs, 1))
        try
            @test occursin("Page 1 of 3", text(get(c, "$DTO/dtoarticle/")))
        finally
            Admin.unregister!(DtoArticle)
        end
        # form: the ModelAdmin's ModelForm (Django's ModelAdmin.form), with a clean of its own
        myform(; kw...) = Juango.ModelForm(DtoArticle; kw..., clean = f -> (get(f.cleaned_data, :title, "") == "bad" && Juango.add_error!(f, :title, "No bad titles.")))
        Admin.register!(DtoArticle; form = myform, fields = [:title, :content])
        try
            r = post(c, "$DTO/dtoarticle/add/", Dict("title" => "bad", "content" => "x"))
            @test r.status == 200 && occursin("No bad titles.", text(r))
            r = post(c, "$DTO/dtoarticle/add/", Dict("title" => "good", "content" => "x"))
            @test r.status == 302 && count(filter(DtoArticle; title = "good")) == 1
        finally
            Admin.unregister!(DtoArticle)
        end
        # get_inline_instances: no inlines on the add page (Django's docs example)
        Admin.register!(DtoSection; inlines = [Admin.TabularInline(DtoArticle; fields = [:content])],
                        get_inline_instances = (req, obj) -> obj === nothing ? Admin.InlineAdmin[] : Admin.InlineAdmin[Admin.TabularInline(DtoArticle; fields = [:content])])
        try
            @test !occursin("dtoarticle_set-TOTAL_FORMS", text(get(c, "$DTO/dtosection/add/")))
            @test occursin("dtoarticle_set-TOTAL_FORMS", text(get(c, "$DTO/dtosection/$(sec.id)/change/")))
        finally
            Admin.unregister!(DtoSection)
        end
        # get_autocomplete_fields: the section a search box
        Admin.register!(DtoSection; search_fields = [:name])
        Admin.register!(DtoArticle; get_autocomplete_fields = req -> [:section])
        try
            @test occursin("data-autocomplete", text(get(c, "$DTO/dtoarticle/add/")))
        finally
            Admin.unregister!(DtoSection); Admin.unregister!(DtoArticle)
        end
        # get_changelist_form: list_editable rows with a form of their own
        rowform(; kw...) = (f = Juango.ModelForm(DtoArticle; kw..., fields = [:title]); f.fields[1].help_text = "row-form-help"; f)
        Admin.register!(DtoArticle; list_display = [:content, :title], list_editable = [:title], get_changelist_form = req -> rowform)
        try
            t = text(get(c, "$DTO/dtoarticle/"))
            @test occursin("form-0-title", t) && occursin("form-TOTAL_FORMS", t)
        finally
            Admin.unregister!(DtoArticle)
        end
        # radio_fields with Admin.HORIZONTAL / Admin.VERTICAL (Django's "radiolist inline" / "radiolist")
        Admin.register!(DtoArticle; radio_fields = Dict(:section => Admin.HORIZONTAL))
        try
            @test occursin("<div id=\"id_section\" class=\"radiolist inline\">", text(get(c, "$DTO/dtoarticle/add/")))
            Admin.register!(DtoArticle; radio_fields = Dict(:section => Admin.VERTICAL))
            @test occursin("<div id=\"id_section\" class=\"radiolist\">", text(get(c, "$DTO/dtoarticle/add/")))
        finally
            Admin.unregister!(DtoArticle)
        end
    end
end

# (the users this file made go: other files in the same process list users)
let us = filter(User; username__startswith = "dto_")
    delete!(filter(through(User, :user_permissions); user__in = us))
    delete!(filter(through(User, :groups); user__in = us))
    delete!(us)
end
