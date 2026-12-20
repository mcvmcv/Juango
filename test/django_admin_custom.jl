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

# (the users this file made go: other files in the same process list users)
let us = filter(User; username__startswith = "dto_")
    delete!(filter(through(User, :user_permissions); user__in = us))
    delete!(filter(through(User, :groups); user__in = us))
    delete!(us)
end
