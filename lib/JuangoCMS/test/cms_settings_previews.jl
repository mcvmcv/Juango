# Previews of settings (src/settings/admin.jl's settings_preview_view) and panels' permissions in every editor form
# (src/admin/panels.jl's panel_for_user), with Wagtail's own tests ported: wagtail/contrib/settings/tests/shared/
# test_preview.py (TestGenericSiteSettingPreview, TestSiteSettingPreview, TestEnablePreviewGenericSetting,
# TestEnablePreviewSiteSetting), and wagtail/admin/tests/test_edit_handlers.py's TestTabbedInterface.test_tabs_permissions
# with a page editor of Wagtail's SecretPage (its FieldPanel(permission = "superuser")). The preview data is kept in the
# session: the tests that look up Wagtail's FormState rows check the preview instead, and test_big_preview_with_signed_cookies
# (the rows keep a signed-cookie session small) waits for FormState. The checks side panel is left out (no content checker).
# julia --project=test lib/JuangoCMS/test/cms_settings_previews.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(ST_SETUP_DONE) || include(joinpath(@__DIR__, "cms_settings_setup.jl"))

module Sp20Tests
using Juango, JuangoCMS
"Wagtail's PreviewableSiteSetting."
@model struct PreviewableSiteSetting <: BaseSiteSetting
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_previewablesitesetting")
end
"Wagtail's PreviewableGenericSetting."
@model struct PreviewableGenericSetting <: BaseGenericSetting
    text = TextField()
    Meta(app_label = "cmstests", table = "cmstests_previewablegenericsetting")
end
JuangoCMS.is_previewable_model(::Type{PreviewableSiteSetting}) = true
JuangoCMS.is_previewable_model(::Type{PreviewableGenericSetting}) = true
JuangoCMS.preview_template(::Union{PreviewableSiteSetting,PreviewableGenericSetting}, req, mode) = "tests/previewable_setting.html"

"Wagtail's SecretPage, its panels in tabs as TestTabbedInterface's: a superuser's field, a tab for a permission, one for another."
@model struct Sp20SecretPage <: Page
    boring_data = TextField(blank = true)
    secret_data = TextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_sp20_secretpage",
         permissions = [("sp20_see_panel", "Can see the custom panel"), ("sp20_other_see_panel", "Can see the other custom panel")])
end
JuangoCMS.edit_handler(::Type{Sp20SecretPage}) = TabbedInterface([
    ObjectList([TitleFieldPanel(:title), FieldPanel(:boring_data), FieldPanel(:slug)]; heading = "Event details"),
    ObjectList([FieldPanel(:secret_data; permission = "superuser")]; heading = "Secret"),
    ObjectList([FieldPanel(:boring_data)]; heading = "Custom Setting", permission = "cmstests.sp20_see_panel"),
    ObjectList([FieldPanel(:boring_data)]; heading = "Other Custom Setting", permission = "cmstests.sp20_other_see_panel")])
end # module Sp20Tests
const SP20 = Sp20Tests

redirect_stdout(devnull) do
    ms = Any[SP20.PreviewableSiteSetting, SP20.PreviewableGenericSetting, SP20.Sp20SecretPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
    Juango.update_permissions!(ms)
end
append!(CMS_EXTRA_TYPES, Any[SP20.Sp20SecretPage])
register_setting(SP20.PreviewableSiteSetting)
register_setting(SP20.PreviewableGenericSetting)

sp20_url(name, T, pk) = reverse_url("cmsadmin:" * name; app_name = Juango.modelmeta(T).app, model_name = lowercase(Juango.modelmeta(T).name), pk = pk)
sp20_json(r) = Juango.JSON.parse(text(r))
"The text of the element with this id."
sp20_by_id(html, id) = (m = match(Regex("id=\"$id\"[^>]*>(.*?)</", "s"), html); m === nothing ? nothing : strip(m.captures[1]))
"The first tag with this attribute (and value), or nothing."
function sp20_tag(html, tag, attr, value = nothing)
    for m in eachmatch(Regex("<$tag\\b[^>]*>"), html)
        t = m.match
        (value === nothing ? occursin(" $attr", t) : occursin(" $attr=\"$value\"", t)) && return t
    end
    nothing
end
sp20_attr(tag, name) = (m = match(Regex("\\s$name=\"([^\"]*)\""), tag); m === nothing ? nothing : m.captures[1])

# --- shared/test_preview.py ---------------------------------------------------------------------------------------------

for (label, T, other) in (("TestGenericSiteSettingPreview", SP20.PreviewableGenericSetting, SP20.PreviewableSiteSetting),
                          ("TestSiteSettingPreview", SP20.PreviewableSiteSetting, SP20.PreviewableGenericSetting))
    @testset "$label" begin
        st_block() do
            site = st_default_site()
            create(SP20.PreviewableGenericSetting; text = "An initial previewable generic setting")
            create(SP20.PreviewableSiteSetting; text = "An initial previewable site setting", site = site)
            setting = first(objects(T))
            url_pk = T === SP20.PreviewableSiteSetting ? setting.site_id : setting.id
            preview_url = sp20_url("settings_preview_on_edit", T, url_pk)
            vname = string(Juango.modelmeta(T).verbose_name)
            post_data = Dict("text" => "An edited $vname")
            c = Client(); u = cms_login(c)
            # test_preview_on_edit_with_valid_then_invalid_data
            r = post(c, preview_url, post_data)
            @test r.status == 200 && sp20_json(r) == Dict("is_valid" => true, "is_available" => true)
            r = post(c, preview_url, Dict{String,Any}())
            @test r.status == 200 && sp20_json(r) == Dict("is_valid" => false, "is_available" => true)
            r = get(c, preview_url)
            @test r.status == 200 && "tests/previewable_setting.html" in r.templates
            html = text(r)
            @test sp20_by_id(html, "current-object") == "An edited $vname"              # (the `object` variable)
            @test sp20_by_id(html, lowercase(string(nameof(T)))) == "An edited $vname"   # (the context processor's: the setting previewed)
            @test sp20_by_id(html, lowercase(string(nameof(other)))) == "An initial $(Juango.modelmeta(other).verbose_name)"
            # (the setting itself isn't changed)
            @test get(objects(T); id = setting.id).text == setting.text
            # test_preview_on_edit_clear_preview_data
            r = delete(c, preview_url)
            @test r.status == 200 && sp20_json(r) == Dict("success" => true)
            r = get(c, preview_url)
            @test r.status == 200 && "cms/admin/generic/preview_error.html" in r.templates
            @test occursin("Preview not available", text(r))
            # test_preview_on_edit_without_permission, test_preview_on_edit_get_without_permission
            st_demote!(u, [st_perm("access_admin")])
            @test assert_redirects(post(c, preview_url, post_data), reverse_url("cmsadmin:home"))
            @test assert_redirects(get(c, preview_url), reverse_url("cmsadmin:home"))
            # (test_big_preview_with_signed_cookies: Wagtail's FormState rows, see the top)
        end
    end
end

for (label, T) in (("TestEnablePreviewGenericSetting", SP20.PreviewableGenericSetting), ("TestEnablePreviewSiteSetting", SP20.PreviewableSiteSetting))
    @testset "$label" begin
        st_block() do
            site = st_default_site()
            create(SP20.PreviewableGenericSetting; text = "An initial previewable generic setting")
            create(SP20.PreviewableSiteSetting; text = "An initial previewable site setting", site = site)
            setting = first(objects(T))
            url_pk = T === SP20.PreviewableSiteSetting ? setting.site_id : setting.id
            c = Client(); cms_login(c)
            # test_show_preview_panel_on_edit
            preview_url = sp20_url("settings_preview_on_edit", T, url_pk)
            r = get(c, sp20_url("settings_edit", T, url_pk))
            @test r.status == 200
            html = text(r)
            @test occursin("data-side-panel=\"preview\"", html)
            toggle = sp20_tag(html, "button", "data-side-panel-toggle", "preview")
            @test toggle !== nothing && sp20_attr(toggle, "data-controller") == "w-tooltip w-kbd" && sp20_attr(toggle, "data-w-kbd-key-value") == "mod+p"
            ctl = sp20_tag(html, "div", "data-controller", "w-preview")
            @test ctl !== nothing && sp20_attr(ctl, "data-w-preview-url-value") == preview_url
            iframe = sp20_tag(html, "iframe", "id", "w-preview-iframe")
            @test iframe !== nothing && sp20_attr(iframe, "data-w-preview-target") == "iframe"
            new_tab = sp20_tag(html, "a", "data-w-preview-target", "newTab")
            @test new_tab !== nothing && sp20_attr(new_tab, "href") == preview_url * "?mode=" && sp20_attr(new_tab, "target") == "_blank"
            @test sp20_tag(html, "select", "data-w-preview-target", "mode") === nothing
            # (the checks side panel: left out, see the top)
        end
    end
end

@testset "a setting that isn't previewable has no preview" begin
    st_block() do
        st_mixin(; site = true)
        c = Client(); cms_login(c)
        site = st_default_site()
        @test !occursin("data-controller=\"w-preview\"", text(get(c, st_edit_url(STG.TestSiteSetting, site.id))))
        @test get(c, sp20_url("settings_preview_on_edit", STG.TestSiteSetting, site.id)).status == 404
    end
end

# --- panels' permissions in the page editor (test_edit_handlers.py TestTabbedInterface.test_tabs_permissions) -------------

@testset "TestTabbedInterface.test_tabs_permissions (the page editor)" begin
    cms_block() do
        home = page_at("/home/")
        page = add_child!(home, SP20.Sp20SecretPage(; title = "Secret page", boring_data = "door hinges", secret_data = "flying saucers"))
        edit_url = reverse_url("cmsadmin:edit"; page_id = page.id)
        tab(html, heading) = occursin(">" * heading * "<", html)
        # (a superuser sees every tab, and the secret field)
        c = Client(); cms_login(c)
        html = text(get(c, edit_url))
        @test all(h -> tab(html, h), ["Event details", "Secret", "Custom Setting", "Other Custom Setting"])
        @test occursin("name=\"secret_data\"", html)
        # (an editor with one of the permissions: neither the superuser's tab nor the other permission's)
        editor = cms_user("cmstest-editor"; groups = ["Site-wide editors"])
        Juango.add!(editor.user_permissions, get(objects(Juango.Permission); codename = "sp20_see_panel"))
        c = Client(); force_login!(c, editor)
        html = text(get(c, edit_url))
        @test tab(html, "Event details") && tab(html, "Custom Setting")
        @test !tab(html, "Secret") && !tab(html, "Other Custom Setting")
        @test !occursin("name=\"secret_data\"", html) && !occursin("flying saucers", html)
        # (the editor's form hasn't the field: saving keeps its value, even when the POST has one)
        r = post(c, edit_url, Dict("title" => "Secret page", "slug" => page.slug, "boring_data" => "rubber sprockets", "secret_data" => "moon landings"))
        @test r.status == 302
        latest = JuangoCMS.latest_revision_as_object(get(objects(SP20.Sp20SecretPage); id = page.id))
        @test latest.boring_data == "rubber sprockets" && latest.secret_data == "flying saucers"
        # (panel_for_user: no permission, no panel; a group's permission leaves the whole group out)
        h = JuangoCMS.panel_for_user(JuangoCMS.edit_handler(SP20.Sp20SecretPage), nothing)
        @test [c_.heading for c_ in h.children] == ["Event details"]
        # (without a user, a form has every field: Wagtail's form class of an unbound panel)
        @test :secret_data in [f.name for f in JuangoCMS.plain_form(JuangoCMS.page_form(SP20.Sp20SecretPage; for_user = nothing)).fields]
    end
end
