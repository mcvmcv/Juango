# What the settings' test files share (cms_settings.jl, cms_settings_admin.jl): Wagtail's setting test models
# (wagtail/test/testapp/models.py), the "cmssettings" app's table (after testing its migration), and the helpers (all
# named st_: test files share one process). Included once.
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- Wagtail's setting test models ----------------------------------------------------------------------------------

module StTests
using Juango, JuangoCMS
@model struct TestSiteSetting <: BaseSiteSetting
    title = CharField(max_length = 100)
    email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_testsitesetting")
end
@model struct TestGenericSetting <: BaseGenericSetting
    title = CharField(max_length = 100)
    email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_testgenericsetting")
end
@model struct TestPermissionedGenericSetting <: BaseGenericSetting
    title = CharField(max_length = 100)
    sensitive_email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_testpermissionedgenericsetting",
         permissions = [("can_edit_sensitive_email_generic_setting", "Can edit sensitive email generic setting.")])
end
JuangoCMS.model_panels(::Type{TestPermissionedGenericSetting}) =
    [FieldPanel(:title), FieldPanel(:sensitive_email; permission = "cmstests.can_edit_sensitive_email_generic_setting")]
@model struct TestPermissionedSiteSetting <: BaseSiteSetting
    title = CharField(max_length = 100)
    sensitive_email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_testpermissionedsitesetting",
         permissions = [("can_edit_sensitive_email_site_setting", "Can edit sensitive email site setting.")])
end
JuangoCMS.model_panels(::Type{TestPermissionedSiteSetting}) =
    [FieldPanel(:title), FieldPanel(:sensitive_email; permission = "cmstests.can_edit_sensitive_email_site_setting")]
@model struct ImportantPagesSiteSetting <: BaseSiteSetting
    sign_up_page = ForeignKey(Page; related_name = "+", null = true, on_delete = :SET_NULL)
    general_terms_page = ForeignKey(Page; related_name = "+", null = true, on_delete = :SET_NULL)
    privacy_policy_page = ForeignKey(Page; related_name = "+", null = true, on_delete = :SET_NULL)
    Meta(app_label = "cmstests", table = "cmstests_importantpagessitesetting")
end
@model struct ImportantPagesGenericSetting <: BaseGenericSetting
    sign_up_page = ForeignKey(Page; related_name = "+", null = true, on_delete = :SET_NULL)
    general_terms_page = ForeignKey(Page; related_name = "+", null = true, on_delete = :SET_NULL)
    privacy_policy_page = ForeignKey(Page; related_name = "+", null = true, on_delete = :SET_NULL)
    Meta(app_label = "cmstests", table = "cmstests_importantpagesgenericsetting", verbose_name = "important pages settings",
         verbose_name_plural = "important pages settings")
end
@model struct IconSiteSetting <: BaseSiteSetting
    Meta(app_label = "cmstests", table = "cmstests_iconsitesetting")
end
@model struct IconGenericSetting <: BaseGenericSetting
    Meta(app_label = "cmstests", table = "cmstests_icongenericsetting")
end
@model struct FileSiteSetting <: BaseSiteSetting
    file = FileField()
    Meta(app_label = "cmstests", table = "cmstests_filesitesetting")
end
@model struct FileGenericSetting <: BaseGenericSetting
    file = FileField()
    Meta(app_label = "cmstests", table = "cmstests_filegenericsetting")
end
# (Wagtail's PanelSiteSettings and the others subclass TestSiteSetting, a multi-table child: here they repeat its
# fields instead, as a Julia struct can't subtype a concrete model and stay a BaseSiteSetting. Not registered, as Wagtail's.)
@model struct PanelSiteSettings <: BaseSiteSetting
    title = CharField(max_length = 100)
    email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_panelsitesettings")
end
@model struct PanelGenericSettings <: BaseGenericSetting
    title = CharField(max_length = 100)
    email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_panelgenericsettings")
end
@model struct TabbedSiteSettings <: BaseSiteSetting
    title = CharField(max_length = 100)
    email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_tabbedsitesettings")
end
@model struct TabbedGenericSettings <: BaseGenericSetting
    title = CharField(max_length = 100)
    email = EmailField(max_length = 50)
    Meta(app_label = "cmstests", table = "cmstests_tabbedgenericsettings")
end
JuangoCMS.model_panels(::Type{PanelSiteSettings}) = [FieldPanel(:title)]
JuangoCMS.model_panels(::Type{PanelGenericSettings}) = [FieldPanel(:title)]
JuangoCMS.edit_handler(::Type{TabbedSiteSettings}) =
    TabbedInterface([ObjectList([FieldPanel(:title)]; heading = "First tab"), ObjectList([FieldPanel(:email)]; heading = "Second tab")])
JuangoCMS.edit_handler(::Type{TabbedGenericSettings}) =
    TabbedInterface([ObjectList([FieldPanel(:title)]; heading = "First tab"), ObjectList([FieldPanel(:email)]; heading = "Second tab")])
# (JuangoCMS: a site setting with child objects, edited with an InlinePanel)
@model struct ClusterSiteSetting <: BaseSiteSetting
    title = CharField(max_length = 100, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_clustersitesetting")
end
@model struct ClusterSiteSettingLink <: Orderable
    setting = ParentalKey(ClusterSiteSetting; related_name = :links, on_delete = :CASCADE)
    url = URLField()
    Meta(app_label = "cmstests", table = "cmstests_clustersitesettinglink")
end
JuangoCMS.model_panels(::Type{ClusterSiteSetting}) = Any[FieldPanel(:title), InlinePanel(:links; label = "link")]
end # module StTests

const STG = StTests
const ST_MODELS = Any[STG.TestSiteSetting, STG.TestGenericSetting, STG.TestPermissionedGenericSetting, STG.TestPermissionedSiteSetting,
                      STG.ImportantPagesSiteSetting, STG.ImportantPagesGenericSetting, STG.IconSiteSetting, STG.IconGenericSetting,
                      STG.FileSiteSetting, STG.FileGenericSetting, STG.PanelSiteSettings, STG.PanelGenericSettings,
                      STG.TabbedSiteSettings, STG.TabbedGenericSettings, STG.ClusterSiteSetting, STG.ClusterSiteSettingLink]
# (Wagtail's @register_setting decorators)
foreach(register_setting, Any[STG.TestSiteSetting, STG.TestGenericSetting, STG.TestPermissionedGenericSetting,
                               STG.TestPermissionedSiteSetting, STG.ImportantPagesSiteSetting, STG.FileSiteSetting, STG.FileGenericSetting])
register_setting(STG.ImportantPagesGenericSetting; name = "important-pages-generic-setting")
register_setting(STG.IconSiteSetting; icon = "tag")
register_setting(STG.IconGenericSetting; icon = "tag")
register_setting(STG.ClusterSiteSetting)

# --- the migration, then the tables made from the models ------------------------------------------------------------

const ST_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["taggit", "cms", "cmssettings"])

@testset "cmssettings migrations" begin
    # (in a block with the fixture: a site for 0002's row)
    cms_block() do; override_settings(; INSTALLED_APPS = ST_APPS) do
        redirect_stdout(devnull) do
            call_command("migrate", "cmssettings", "0001")
        end
        @test Juango.table_exists(Juango.backend(), "cmssettings_groupsitepermission")
        # (0002: the rows moved to the cms app's table, cms 0019's, and the table dropped)
        group, site = create(Juango.Group; name = "cmstest st migration"), first(objects(JuangoCMS.Site))
        perm = first(objects(Juango.Permission))
        Juango.execute("INSERT INTO cmssettings_groupsitepermission (group_id, site_id, permission_id) VALUES (?, ?, ?)",
                       Any[group.id, site.id, perm.id])
        # (the old content type, with a permission: deleted with it)
        old_ct = first(get_or_create(Juango.ContentType; app_label = "cmssettings", model = "groupsitepermission"))
        create(Juango.Permission; content_type_id = old_ct.id, codename = "rz_old_gsp", name = "Old site permission")
        redirect_stdout(devnull) do
            call_command("migrate", "cmssettings")
        end
        @test !Juango.table_exists(Juango.backend(), "cmssettings_groupsitepermission")
        @test exists(filter(objects(GroupSitePermission); group_id = group.id, permission_id = perm.id))
        @test Juango.modelmeta(GroupSitePermission).app == "cms"
        @test !exists(filter(objects(Juango.ContentType); app_label = "cmssettings", model = "groupsitepermission"))
        @test !exists(filter(objects(Juango.Permission); codename = "rz_old_gsp", content_type__app_label = "cmssettings"))
        # (reversed: the table again, with the rows)
        redirect_stdout(devnull) do
            call_command("migrate", "cmssettings", "0001")
        end
        @test Juango.table_exists(Juango.backend(), "cmssettings_groupsitepermission")
        @test Int(only(Juango.execute("SELECT group_id FROM cmssettings_groupsitepermission"))[:group_id]) == group.id
        redirect_stdout(devnull) do
            call_command("migrate", "cmssettings", "zero")
        end
        @test !Juango.table_exists(Juango.backend(), "cmssettings_groupsitepermission")
        delete!(objects(GroupSitePermission))
    end; end
end

redirect_stdout(devnull) do
    ms = Any[ST_MODELS...]                 # (GroupSitePermission: the cms app's, made in cms_setup.jl)
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
override_settings(; INSTALLED_APPS = ST_APPS) do
    redirect_stdout(devnull) do
        call_command("migrate", "cmssettings", "--fake")
    end
    Juango.update_permissions!(Any[GroupSitePermission, ST_MODELS...])
end

# --- helpers --------------------------------------------------------------------------------------------------------

const ST_HOSTS = ["testserver", "localhost", "other", "example.com", "noneoftheabove.example.com", "third.example.com",
                  "no-site-match.example"]
const StSite = JuangoCMS.Site

"Wagtail's TestCase for settings (no fixture): the cms and settings apps installed, the settings context processor on."
function st_block(f)
    cms_block(; fixture = false, ALLOWED_HOSTS = ST_HOSTS,
              CONTEXT_PROCESSORS = vcat(collect(Juango.settings.CONTEXT_PROCESSORS), Any[cp_cms_settings])) do
        override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmssettings"])) do
            st_initial_pages()
            JuangoCMS.clear_site_root_paths_cache!()
            try
                f()
            finally
                # (while the app is installed: cms_block deletes the test groups after, when the table no longer counts)
                delete!(objects(GroupSitePermission))
            end
        end
    end
end
"What the cms migrations make (Wagtail's TestCase without a fixture): the root and home pages and the default site."
function st_initial_pages()
    ct = get_for_model(Page)
    create(Page; title = "Root", draft_title = "Root", slug = "root", content_type_id = ct.id, path = "0001", depth = 1,
           numchild = 1, url_path = "/")
    home = create(Page; title = "Welcome to your new JuangoCMS site!", draft_title = "Welcome to your new JuangoCMS site!",
                  slug = "home", content_type_id = ct.id, path = "00010001", depth = 2, numchild = 0, url_path = "/home/")
    create(StSite; hostname = "localhost", root_page_id = home.id, is_default_site = true)
    nothing
end
st_default_site() = get(objects(StSite); is_default_site = true)
"Wagtail's `Page.objects.get(pk=2)`: the home page."
st_home() = get(objects(Page); depth = 2, slug = "home")

"""
Wagtail's SiteSettingsTestMixin / GenericSettingsTestMixin setUp: another root page and a site "other" for it, and the
settings (`site = true`: a TestSiteSetting for each site; else one TestGenericSetting).
"""
function st_mixin(; site::Bool)
    root = get(objects(Page); depth = 1)
    other_home = add_child!(root, Page(; title = "Other Root"))
    default_site = st_default_site()
    if site
        default_settings = create(STG.TestSiteSetting; title = "Site title", email = "initial@example.com", site = default_site)
        other_site = create(StSite; hostname = "other", root_page = other_home)
        other_settings = create(STG.TestSiteSetting; title = "Other title", email = "other@other.com", site = other_site)
    else
        other_site = create(StSite; hostname = "other", root_page = other_home)
        default_settings = create(STG.TestGenericSetting; title = "Default GenericSettings title", email = "email@example.com")
        other_settings = nothing
    end
    JuangoCMS.clear_site_root_paths_cache!()
    (; default_site, other_site, default_settings, other_settings, other_home)
end
"Wagtail's get_dummy_request(site=site): a GET of / with the site's host."
st_request(site) = cms_request("/"; site = site)

"Render a template with a request, so the context processors run (Django's `Template(...).render(RequestContext(request))`)."
st_render(req, src) = Juango.render(Juango.Template(src), Dict{String,Any}(); request = req)
"Render a template with this context and no context processors (Django's `Template(...).render(Context(...))`)."
st_render_ctx(src, ctx = Dict{String,Any}()) = Juango.render(Juango.Template(src), ctx)

"Wagtail's login_only_admin: a user who may only use the editor, logged in."
st_login_only_admin(c) = (u = cms_user("cmstest-admin"; access_admin = true); force_login!(c, u); u)
"A model permission: the editor's `access_admin`, or a setting model's (by codename)."
st_perm(code, model = nothing) = model === nothing ? get(objects(Juango.Permission); codename = code) :
                                 get(objects(Juango.Permission); content_type = get_for_model(model), codename = code)
"Wagtail's grant_default_site_permission: a group \"Site Owners\" that may change TestSiteSetting on the default site."
function st_grant_default_site_permission(u)
    g = create(Juango.Group; name = "cmstest Site Owners")
    grant_site_permission!(g, st_default_site(), "change_testsitesetting"; model = STG.TestSiteSetting)
    Juango.add!(u.groups, g)
    g
end
"Wagtail's `self.user.is_superuser = False` and `user_permissions.add(...)`."
function st_demote!(u, perms)
    u.is_superuser = false
    save!(u)
    foreach(p -> Juango.add!(u.user_permissions, p), perms)
    u
end
st_edit_url(T, pk) = reverse_url("cmsadmin:settings_edit"; app_name = Juango.modelmeta(T).app, model_name = lowercase(Juango.modelmeta(T).name), pk = pk)
st_start_url(T) = reverse_url("cmsadmin:settings_edit"; app_name = Juango.modelmeta(T).app, model_name = lowercase(Juango.modelmeta(T).name))
st_redirects(r, url; status = 302) = r.status == status && Juango.getheader(r, "Location") == url
st_reload(o) = get(objects(typeof(o)); id = o.id)
st_field_names(r) = Symbol[f.name for f in JuangoCMS.plain_form(r.context["form"]).fields]

const ST_SETUP_DONE = true
