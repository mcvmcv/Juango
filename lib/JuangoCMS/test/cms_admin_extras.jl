# Leftovers of the editor (#438): an InlinePanel's child panels from the child model's `model_panels` filtered by their
# `permission` (Wagtail's Panel.permission, which its InlinePanel's child panels have too), and `register_setting`'s
# decorator form with options (Wagtail's `@register_setting(icon=...)`). The others are tested with their kind: the image
# and document listings' autocomplete in cms_images_admin.jl and cms_documents_admin.jl, `fields=` narrowed to methods
# in cms_search_fuzzy.jl, GroupSitePermission's move to the cms app in cms_setup.jl and cms_settings_setup.jl.
# Helpers are named pv_.
# julia --project=test lib/JuangoCMS/test/cms_admin_extras.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(ST_MODELS) || include(joinpath(@__DIR__, "cms_settings_setup.jl"))

module PvAdminTests
using Juango, JuangoCMS
"A page with child objects edited in an InlinePanel whose panels are the child model's."
@model struct PvPanelPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_pv_panelpage", verbose_name = "panel page")
end
"The child: a field every editor sees, and one only superusers see (its panel's `permission`)."
@model struct PvPanelItem <: Orderable
    page = ParentalKey(PvPanelPage; related_name = :items, on_delete = :CASCADE)
    name = CharField(max_length = 255, blank = true)
    secret_note = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_pv_panelitem")
end
JuangoCMS.model_panels(::Type{PvPanelItem}) = Any[:name, FieldPanel(:secret_note; permission = "superuser")]
JuangoCMS.content_panels(::Type{PvPanelPage}) = Panel[TitleFieldPanel(:title), InlinePanel(:items; label = "item")]
end # module PvAdminTests

redirect_stdout(devnull) do
    ms = Any[PvAdminTests.PvPanelPage, PvAdminTests.PvPanelItem]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
push!(CMS_EXTRA_TYPES, PvAdminTests.PvPanelPage)

"The field names of the field panels in panels."
pv_panel_fields(ps) = [p.field_name for p in JuangoCMS.field_panels(ps)]
"The names of the inputs of an InlinePanel's children in an edit form (`items-0-name` -> `name`)."
pv_item_inputs(html) = sort!(unique([m.captures[1] for m in eachmatch(r"name=\"items-\d+-([a-z_]+)\"", html)]))

@testset "InlinePanel child panels by permission" begin
    cms_block() do
        P, I = PvAdminTests.PvPanelPage, PvAdminTests.PvPanelItem
        home = page_at("/home/")
        page = add_child!(home, P(; title = "Panels", slug = "panels"))
        create(I; page = page, name = "First", secret_note = "Hush", sort_order = 0)
        r = only(c for c in JuangoCMS.child_relations(P) if c.name === :items)
        # (bound to a user: the child model's panels as that user sees them; unbound: all of them)
        ip = InlinePanel(:items)
        admin = cms_user("cmstest-admin"; superuser = true)
        editor = cms_user("cmstest-editor"; access_admin = true)
        @test pv_panel_fields(JuangoCMS.inline_child_panels(ip, r)) == [:name, :secret_note]
        @test pv_panel_fields(JuangoCMS.inline_child_panels(JuangoCMS.panel_for_user(ip, admin), r)) == [:name, :secret_note]
        @test pv_panel_fields(JuangoCMS.inline_child_panels(JuangoCMS.panel_for_user(ip, editor), r)) == [:name]
        # (the edit form: a superuser's has the field, an editor's hasn't, and an editor's save keeps its value)
        c = Client(); cms_login(c)
        edit = reverse_url("cmsadmin:edit"; page_id = page.id)
        @test "secret_note" in pv_item_inputs(text(get(c, edit)))
        group = create(Juango.Group; name = "cmstest panel editors")
        grant_page_permission!(group, home, "change"); grant_page_permission!(group, home, "add")
        Juango.add!(editor.groups, group)
        ce = Client(); force_login!(ce, editor)
        h = text(get(ce, edit))
        @test "name" in pv_item_inputs(h) && !("secret_note" in pv_item_inputs(h))
        item = only(collect(filter(objects(I); page_id = page.id)))
        r = post(ce, edit, Dict("title" => "Panels", "slug" => "panels", "items-TOTAL_FORMS" => "1", "items-INITIAL_FORMS" => "1",
                                "items-MIN_NUM_FORMS" => "0", "items-MAX_NUM_FORMS" => "1000", "items-0-id" => string(item.id),
                                "items-0-name" => "Renamed", "items-0-secret_note" => "Changed", "items-0-ORDER" => "1", "items-0-DELETE" => ""))
        @test r.status in (200, 302)
        # (the draft's revision has the child as the editor left it: renamed, its secret note kept)
        rev = JuangoCMS.latest_revision_of(get(objects(P); id = page.id))
        if rev !== nothing
            items = get(rev.content, "items", Any[])
            @test any(x -> get(x, "name", nothing) == "Renamed" && get(x, "secret_note", nothing) == "Hush", items)
        end
    end
end

@testset "register_setting with options, decorator style" begin
    T = STG.IconSiteSetting
    old = JuangoCMS.SETTING_ENTRIES[T]
    JuangoCMS.unregister_setting(T)
    try
        @test !haskey(JuangoCMS.SETTING_ENTRIES, T)
        reg = register_setting(icon = "doc-full", order = 5)
        @test (T |> reg) === T
        @test JuangoCMS.SETTING_ENTRIES[T].icon == "doc-full" && JuangoCMS.SETTING_ENTRIES[T].menu_kw[:order] == 5
        @test T in JuangoCMS.SETTING_MODELS
    finally
        JuangoCMS.unregister_setting(T)
        register_setting(T; icon = old.icon, old.menu_kw...)
    end
    @test JuangoCMS.SETTING_ENTRIES[T].icon == "tag"
end
