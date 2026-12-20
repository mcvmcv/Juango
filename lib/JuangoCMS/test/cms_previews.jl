# Previews in the editor (src/admin/previews.jl): preview modes and sizes, the auto-updating preview panel, clearing the
# preview data, with Wagtail's own tests ported: wagtail/admin/tests/pages/test_preview.py (TestPreview's tests that
# cms_admin.jl and cms_inline.jl don't have, TestEnablePreview, TestDisablePreviewButton) and the snippets' panel tests
# of wagtail/snippets/tests/test_preview.py (TestEnablePreview's panel, TestPreview's clear_preview_data), with the preview
# data in FormState rows (test_preview_on_edit_expiry and test_big_preview_with_signed_cookies included; there's no
# freeze_time: the expiry test makes the row old).
# julia --project=test lib/JuangoCMS/test/cms_previews.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))

module EdPreviewTests
using Juango, JuangoCMS
"Wagtail's MultiPreviewModesPage: two modes, the second the default, a template for each."
@model struct MultiPreviewModesPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_multipreviewmodespage", template = "tests/simple_page.html")
end
const PREVIEW_TEMPLATES = Dict("original" => "tests/simple_page.html", "alt#1" => "tests/simple_page_alt.html")
JuangoCMS.preview_modes(::MultiPreviewModesPage) = [("original", "Original"), ("alt#1", "Alternate")]
JuangoCMS.default_preview_mode(::MultiPreviewModesPage) = "alt#1"
JuangoCMS.page_preview_template(p::MultiPreviewModesPage, req, mode) = get(PREVIEW_TEMPLATES, mode, nothing)
"Wagtail's CustomPreviewSizesPage (CUSTOM_PREVIEW_SIZES, desktop the default)."
@model struct CustomPreviewSizesPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_custompreviewsizespage", template = "tests/simple_page.html")
end
JuangoCMS.preview_sizes(::CustomPreviewSizesPage) =
    [Dict{String,Any}("name" => "custom-mobile", "icon" => "mobile-alt", "device_width" => 412, "label" => "Custom mobile preview"),
     Dict{String,Any}("name" => "desktop", "icon" => "desktop", "device_width" => 1280, "label" => "Original desktop")]
JuangoCMS.default_preview_size(::CustomPreviewSizesPage) = "desktop"
"Wagtail's StreamPage, whose `preview_modes = []` (cms_blocks.jl has a StreamPage of its own: this one's for previews)."
@model struct NoPreviewStreamPage <: Page
    body = StreamField([:text => CharBlock()])
    Meta(app_label = "cmstests", table = "cmstests_nopreviewstreampage", template = "tests/simple_page.html")
end
JuangoCMS.preview_modes(::NoPreviewStreamPage) = Tuple{String,String}[]
end # module EdPreviewTests
const EDPV = EdPreviewTests

redirect_stdout(devnull) do
    ms = Any[EDPV.MultiPreviewModesPage, EDPV.CustomPreviewSizesPage, EDPV.NoPreviewStreamPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, ms)
end

ed_pv_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
ed_pv_json(r) = Juango.JSON.parse(text(r))
const ED_PV_FORMSETS = Dict{String,Any}("$n-$k" => "0" for n in ("carousel_items", "speakers", "related_links", "head_counts")
                                        for k in ("TOTAL_FORMS", "INITIAL_FORMS", "MIN_NUM_FORMS", "MAX_NUM_FORMS"))
"The first tag of some HTML with an attribute's value (`attr=\"value\"`), or nothing."
function ed_pv_tag(html, tag, attr, value = nothing)
    pat = value === nothing ? "<$tag\\b(?:[^>\"]|\"[^\"]*\")*\\s$attr(?:=\"[^\"]*\")?(?:[^>\"]|\"[^\"]*\")*>" :
          "<$tag\\b(?:[^>\"]|\"[^\"]*\")*\\s$attr=\"$(join(c in "\\^\$.|?*+()[]{}" ? "\\" * c : string(c) for c in value))\"(?:[^>\"]|\"[^\"]*\")*>"
    m = match(Regex(pat), html)
    m === nothing ? nothing : m.match
end
ed_pv_attr(tag, name) = (m = match(Regex("\\s$name=\"([^\"]*)\""), tag); m === nothing ? nothing : m.captures[1])
ed_pv_has(tag, name) = occursin(Regex("\\s$name(=|\\s|>|/)"), tag)
"The preview panel's controller (`[data-controller=\"w-preview\"]`): its HTML up to the panel's end."
function ed_pv_controller(html)
    i = findfirst("data-controller=\"w-preview\"", html)
    i === nothing && return nothing
    s = findprev('<', html, first(i))
    e = findnext("<!-- /w-preview -->", html, s)
    html[s:(e === nothing ? lastindex(html) : last(e))]
end
"Wagtail's assertions on a preview panel: its URL, the iframe, the new tab link, the mode select (or none)."
function ed_pv_panel_ok(html, preview_url, new_tab_url; modes::Bool)
    ctl = ed_pv_controller(html)
    ctl === nothing && return false
    ok = ed_pv_attr(ed_pv_tag(ctl, "div", "data-controller", "w-preview"), "data-w-preview-url-value") == preview_url
    iframe = ed_pv_tag(ctl, "iframe", "id", "w-preview-iframe")
    ok &= iframe !== nothing && ed_pv_attr(iframe, "data-w-preview-target") == "iframe"
    a = ed_pv_tag(ctl, "a", "data-w-preview-target", "newTab")
    ok &= a !== nothing && ed_pv_attr(a, "href") == new_tab_url && ed_pv_attr(a, "target") == "_blank"
    sel = ed_pv_tag(ctl, "select", "data-w-preview-target", "mode")
    if modes
        ok &= sel !== nothing && ed_pv_attr(sel, "id") == "id_preview_mode"
        default_option = ed_pv_tag(ctl, "option", "value", "alt#1")
        other_option = ed_pv_tag(ctl, "option", "value", "original")
        ok &= default_option !== nothing && ed_pv_has(default_option, "selected") && other_option !== nothing && !ed_pv_has(other_option, "selected")
    else
        ok &= sel === nothing
    end
    ok
end
"The preview side panel's toggle (Wagtail's: a w-tooltip w-kbd button with mod+p)."
function ed_pv_toggle_ok(html)
    b = ed_pv_tag(html, "button", "data-side-panel-toggle", "preview")
    occursin("data-side-panel=\"preview\"", html) && b !== nothing &&
        ed_pv_attr(b, "data-controller") == "w-tooltip w-kbd" && ed_pv_attr(b, "data-w-kbd-key-value") == "mod+p"
end
function ed_pv_not_available(r)
    r.status == 200 && occursin("<title>Preview not available - JuangoCMS</title>", text(r)) &&
        occursin("<h1 class=\"preview-error__title\">Preview not available</h1>", text(r))
end

# --- test_preview.py: TestPreview ---------------------------------------------------------------------------------------

@testset "wagtail test_preview: TestPreview" begin
    cms_block() do
        create(CT.EventCategory; name = "Meetings")
        parties = create(CT.EventCategory; name = "Parties")
        holidays = create(CT.EventCategory; name = "Holidays")
        home_page = page_at("/home/")
        event_page = page_at("/home/events/christmas/")
        c = Client(); user = cms_login(c)
        post_data = merge(Dict{String,Any}("title" => "Beach party", "slug" => "beach-party", "body" => "<p>party on wayne</p>",
                                           "date_from" => "2017-08-01", "audience" => "public", "location" => "the beach", "cost" => "six squid",
                                           "categories" => [string(parties.id), string(holidays.id)],
                                           "comments-TOTAL_FORMS" => "0", "comments-INITIAL_FORMS" => "0", "comments-MIN_NUM_FORMS" => "0",
                                           "comments-MAX_NUM_FORMS" => "1000"), ED_PV_FORMSETS)
        add_url = ed_pv_url("preview_on_add"; app = "cmstests", model = "eventpage", parent_page_id = home_page.id)
        edit_url = ed_pv_url("preview_on_edit"; page_id = event_page.id)
        shows_beach_party(r) = r.status == 200 && "tests/event_page.html" in r.templates && occursin("Beach party", text(r)) &&
                               occursin("<li>Parties</li>", text(r)) && occursin("<li>Holidays</li>", text(r))
        # test_preview_on_create_with_incorrect_site_hostname
        site = get(objects(JuangoCMS.Site); is_default_site = true)
        update!(filter(objects(JuangoCMS.Site); is_default_site = true); hostname = "bad.example.com")
        JuangoCMS.clear_site_root_paths_cache!()
        r = post(c, add_url, post_data)
        @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => true, "is_available" => true)
        @test shows_beach_party(get(c, add_url))
        # test_preview_on_edit_with_incorrect_site_hostname (its userbar: cms_userbar.jl)
        r = post(c, edit_url, post_data)
        @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => true, "is_available" => true)
        @test shows_beach_party(get(c, edit_url))
        # (#582: the preview panel frames the GET, so it's SAMEORIGIN whatever X_FRAME_OPTIONS says: Wagtail's
        # xframe_options_sameorigin_override on PreviewOnEdit.get and PreviewOnCreate.get)
        @test Juango.getheader(get(c, add_url), "X-Frame-Options") == "SAMEORIGIN"
        @test Juango.getheader(get(c, edit_url), "X-Frame-Options") == "SAMEORIGIN"
        update!(filter(objects(JuangoCMS.Site); id = site.id); hostname = site.hostname)
        JuangoCMS.clear_site_root_paths_cache!()
        # test_preview_on_edit_with_valid_then_invalid_data
        r = post(c, edit_url, merge(post_data, Dict("date_to" => "1234-56-78")))
        @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => false, "is_available" => true)
        @test shows_beach_party(get(c, edit_url))          # (the last valid data)
        # test_preview_on_create_clear_preview_data, test_preview_on_edit_clear_preview_data
        for url in (add_url, edit_url)
            r = delete(c, url)
            @test r.status == 200 && ed_pv_json(r) == Dict("success" => true)
            r = get(c, url)
            @test ed_pv_not_available(r) && "cms/admin/pages/preview_error.html" in r.templates
        end
        # test_preview_on_create_with_deferred_required_fields
        r = post(c, add_url, merge(Dict{String,Any}("title" => "Bare minimum", "slug" => "bare-minimum"), ED_PV_FORMSETS))
        @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, add_url)
        @test r.status == 200 && "tests/event_page.html" in r.templates && occursin("Bare minimum", text(r))
        # test_preview_on_edit_with_deferred_required_fields
        r = post(c, edit_url, merge(Dict{String,Any}("title" => "Bare minimum", "slug" => "bare-minimum"), ED_PV_FORMSETS))
        @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => true, "is_available" => true)
        r = get(c, edit_url)
        @test r.status == 200 && "tests/event_page.html" in r.templates && occursin("Bare minimum", text(r))
        # test_preview_on_create_without_title_and_slug, test_preview_on_edit_without_title_and_slug
        for url in (add_url, edit_url)
            r = post(c, url, ED_PV_FORMSETS)
            @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => true, "is_available" => true)
            r = get(c, url)
            @test r.status == 200 && "tests/event_page.html" in r.templates && occursin("Placeholder title", text(r))
        end
        # test_preview_modes
        url = ed_pv_url("preview_on_add"; app = "cmstests", model = "multipreviewmodespage", parent_page_id = home_page.id)
        r = post(c, url, Dict("title" => "Test", "slug" => "test"))
        @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => true, "is_available" => true)
        for (params, template) in [("", "tests/simple_page_alt.html"), ("?mode=original", "tests/simple_page.html"),
                                   ("?mode=alt%231", "tests/simple_page_alt.html")]
            r = get(c, url * params)
            @test r.status == 200 && template in r.templates
        end
        # test_preview_sizes
        page = add_child!(home_page, EDPV.CustomPreviewSizesPage(; title = "Custom preview size"))
        r = get(c, ed_pv_url("edit"; page_id = page.id))
        @test r.status == 200
        radios = [m.match for m in eachmatch(r"<input\b(?:[^>\"]|\"[^\"]*\")*>", text(r)) if occursin("type=\"radio\"", m.match) && occursin("name=\"preview-size\"", m.match)]
        @test length(radios) == 2
        @test ed_pv_attr(radios[1], "data-device-width") == "412" && ed_pv_attr(radios[1], "aria-label") == "Custom mobile preview"
        @test !ed_pv_has(radios[1], "checked")
        @test ed_pv_attr(radios[2], "data-device-width") == "1280" && ed_pv_attr(radios[2], "aria-label") == "Original desktop"
        @test ed_pv_has(radios[2], "checked")
        # test_preview_on_create_without_permissions, test_preview_on_create_get_without_permissions,
        # test_preview_on_edit_without_permissions, test_preview_on_edit_get_without_permissions
        nc = Client(); force_login!(nc, cms_user("cmstest-admin"; access_admin = true))
        home = ed_pv_url("home")
        for url in (add_url, edit_url)
            @test assert_redirects(post(nc, url, post_data), home)
            @test assert_redirects(get(nc, url), home)
        end
        # (the preview data is a FormState row for the user and the page, the parent's id for a page being added)
        rows(page_or_type, oid, parent = "") = filter(objects(FormState); user_id = user.pk, content_type_id = get_for_model(page_or_type).id,
                                                        object_id = string(oid), parent_object_id = string(parent))
        @test post(c, edit_url, post_data).status == 200 && count(rows(CT.EventPage, event_page.id)) == 1
        @test post(c, add_url, post_data).status == 200 && count(rows(CT.EventPage, "", home_page.id)) == 1
        @test post(c, edit_url, post_data).status == 200 && count(rows(CT.EventPage, event_page.id)) == 1     # (updated, not added)
        # test_preview_on_edit_expiry: a row not updated for FormState.STALE_TIMEOUT is deleted when the next data is kept
        update!(rows(CT.EventPage, event_page.id); last_updated_at = Juango.timezone_now() - JuangoCMS.FORM_STATE_STALE_TIMEOUT - Dates.Second(1))
        @test get(c, edit_url).status == 200
        home_url = ed_pv_url("preview_on_edit"; page_id = home_page.id)
        @test post(c, home_url, post_data).status == 200
        @test get(c, home_url).status == 200
        @test count(rows(CT.EventPage, event_page.id)) == 0 && count(rows(CT.EventPage, "", home_page.id)) == 1
        @test ed_pv_not_available(get(c, edit_url))
        # test_big_preview_with_signed_cookies: the data isn't in the session, so a signed-cookie session stays small
        Juango.override_settings(; SESSION_ENGINE = :signed_cookies) do
            sc = Client(); force_login!(sc, user)
            big = merge(post_data, Dict("body" => join(("<p>" * "block number $i " ^ (i * 64) * "</p>" for i in 1:64))))
            r = post(sc, edit_url, big)
            @test r.status == 200 && ed_pv_json(r) == Dict("is_valid" => true, "is_available" => true)
            @test sum(length(k) + length(v) for (k, v) in sc.cookies) <= 4096
            @test count(rows(CT.EventPage, event_page.id)) == 1
            @test get(sc, edit_url).status == 200
        end
    end
end

# --- test_preview.py: TestEnablePreview, TestDisablePreviewButton --------------------------------------------------------

@testset "wagtail test_preview: TestEnablePreview, TestDisablePreviewButton" begin
    cms_block() do
        root_page = get(objects(Page); id = 2)
        c = Client(); user = cms_login(c)
        single = add_child!(root_page, CT.SimplePage(; title = "Single preview mode", content = "foo"))
        multiple = add_child!(root_page, EDPV.MultiPreviewModesPage(; title = "Multiple preview modes"))
        on_add(name, model) = ed_pv_url(name; app = "cmstests", model = model, parent_page_id = root_page.id)
        on_edit(name, page) = ed_pv_url(name; page_id = page.id)
        # test_show_preview_panel_on_create_with_single_mode
        r = get(c, on_add("add", "simplepage"))
        @test r.status == 200 && ed_pv_toggle_ok(text(r))
        @test ed_pv_panel_ok(text(r), on_add("preview_on_add", "simplepage"), on_add("preview_on_add", "simplepage") * "?mode="; modes = false)
        # test_show_preview_panel_on_create_with_multiple_modes
        r = get(c, on_add("add", "multipreviewmodespage"))
        @test r.status == 200 && occursin("data-side-panel-toggle=\"preview\"", text(r)) && occursin("data-side-panel=\"preview\"", text(r))
        @test ed_pv_panel_ok(text(r), on_add("preview_on_add", "multipreviewmodespage"),
                             on_add("preview_on_add", "multipreviewmodespage") * "?mode=alt%231"; modes = true)
        # test_show_preview_panel_on_edit_with_single_mode
        r = get(c, on_edit("edit", single))
        @test r.status == 200 && ed_pv_toggle_ok(text(r))
        preview_url = on_edit("preview_on_edit", single)
        @test ed_pv_panel_ok(text(r), preview_url, preview_url * "?mode="; modes = false)
        ctl = ed_pv_controller(text(r))
        # (a default interval of 500ms, the hidden spinner, no buttons: the refresh button in particular)
        @test ed_pv_attr(ed_pv_tag(ctl, "div", "data-controller", "w-preview"), "data-w-preview-auto-update-interval-value") == "500"
        spinner = ed_pv_tag(ctl, "div", "data-w-preview-target", "spinner")
        @test spinner !== nothing && ed_pv_has(spinner, "hidden") && occursin(r"<svg[^>]*class=\"[^\"]*\bicon-spinner\b", ctl)
        @test !occursin("<button", ctl)
        # test_show_preview_panel_on_edit_with_multiple_modes
        r = get(c, on_edit("edit", multiple))
        @test r.status == 200 && occursin("data-side-panel-toggle=\"preview\"", text(r)) && occursin("data-side-panel=\"preview\"", text(r))
        preview_url = on_edit("preview_on_edit", multiple)
        @test ed_pv_panel_ok(text(r), preview_url, preview_url * "?mode=alt%231"; modes = true)
        # test_custom_auto_update_interval
        override_settings(; WAGTAIL_AUTO_UPDATE_PREVIEW_INTERVAL = 12345) do
            ctl = ed_pv_controller(text(get(c, on_edit("edit", single))))
            @test ed_pv_attr(ed_pv_tag(ctl, "div", "data-controller", "w-preview"), "data-w-preview-url-value") == on_edit("preview_on_edit", single)
            @test ed_pv_attr(ed_pv_tag(ctl, "div", "data-controller", "w-preview"), "data-w-preview-auto-update-interval-value") == "12345"
            spinner = ed_pv_tag(ctl, "div", "data-w-preview-target", "spinner")
            @test spinner !== nothing && ed_pv_has(spinner, "hidden")
            @test !occursin("<button", ctl)
        end
        # test_disable_auto_update_using_zero_interval
        override_settings(; WAGTAIL_AUTO_UPDATE_PREVIEW_INTERVAL = 0) do
            ctl = ed_pv_controller(text(get(c, on_edit("edit", single))))
            @test ed_pv_attr(ed_pv_tag(ctl, "div", "data-controller", "w-preview"), "data-w-preview-auto-update-interval-value") == "0"
            @test ed_pv_tag(ctl, "div", "data-w-preview-target", "spinner") === nothing
            b = ed_pv_tag(ctl, "button", "type")
            @test b !== nothing && ed_pv_attr(b, "data-controller") == "w-progress"
            m = match(r"<button\b[^>]*>(.*?)</button>"s, ctl)
            @test strip(replace(m[1], r"<[^>]*>" => "")) == "Refresh"
        end
        # test_show_preview_on_revisions_list
        latest_revision = save_revision!(specific(single); log_action = true)
        r = get(c, on_edit("history", single))
        @test occursin("<a href=\"$(ed_pv_url("revisions_view"; page_id = single.id, revision_id = latest_revision.id))\">Preview</a>", text(r))
        # TestDisablePreviewButton: test_disable_preview_on_create
        r = get(c, on_add("add", "nopreviewstreampage"))
        @test r.status == 200
        for s in ("data-side-panel-toggle=\"preview\"", "data-side-panel=\"preview\"", "data-controller=\"w-preview\"", on_add("preview_on_add", "nopreviewstreampage"))
            @test !occursin(s, text(r))
        end
        # test_disable_preview_on_edit
        stream_page = add_child!(root_page, EDPV.NoPreviewStreamPage(; title = "stream page", body = [(:text, "hello")]))
        r = get(c, on_edit("edit", stream_page))
        @test r.status == 200
        for s in ("data-side-panel-toggle=\"preview\"", "data-side-panel=\"preview\"", "data-controller=\"w-preview\"", on_edit("preview_on_edit", stream_page))
            @test !occursin(s, text(r))
        end
        # test_disable_preview_on_revisions_list
        latest_revision = save_revision!(specific(stream_page); log_action = true)
        r = get(c, on_edit("history", stream_page))
        @test r.status == 200 && !occursin(ed_pv_url("revisions_view"; page_id = stream_page.id, revision_id = latest_revision.id), text(r))
    end
end

# --- snippets/tests/test_preview.py ---------------------------------------------------------------------------------------

@testset "wagtail snippets test_preview: TestEnablePreview (the panel), TestPreview (clear_preview_data)" begin
    sn_block() do
        c, _ = sn_login()
        single = create(ST.PreviewableModel; text = "Single preview mode")
        multiple = create(ST.MultiPreviewModesModel; text = "Multiple preview modes")
        # test_show_preview_panel_on_create_with_single_mode, ..._on_edit_with_single_mode
        for url in (sn_url(ST.PreviewableModel, "add"), sn_url(ST.PreviewableModel, "edit", single))
            r = get(c, url)
            pu = occursin("/edit/", url) ? sn_url(ST.PreviewableModel, "preview_on_edit", single) : sn_url(ST.PreviewableModel, "preview_on_add")
            @test r.status == 200 && ed_pv_toggle_ok(text(r))
            @test ed_pv_panel_ok(text(r), pu, pu * "?mode="; modes = false)
        end
        # test_show_preview_panel_on_create_with_multiple_modes, ..._on_edit_with_multiple_modes
        # (MultiPreviewModesModel's modes: Normal "" and "alt#1", the default)
        r = get(c, sn_url(ST.MultiPreviewModesModel, "edit", multiple))
        pu = sn_url(ST.MultiPreviewModesModel, "preview_on_edit", multiple)
        ctl = ed_pv_controller(text(r))
        @test ed_pv_attr(ed_pv_tag(ctl, "div", "data-controller", "w-preview"), "data-w-preview-url-value") == pu
        @test ed_pv_attr(ed_pv_tag(ctl, "a", "data-w-preview-target", "newTab"), "href") == pu * "?mode=alt%231"
        sel = ed_pv_tag(ctl, "select", "data-w-preview-target", "mode")
        @test sel !== nothing && ed_pv_attr(sel, "id") == "id_preview_mode"
        @test ed_pv_has(ed_pv_tag(ctl, "option", "value", "alt#1"), "selected") && !ed_pv_has(ed_pv_tag(ctl, "option", "value", ""), "selected")
        # TestDisablePreviewWithEmptyModes: no panel
        np = create(ST.NonPreviewableModel; text = "Preview-disabled snippet")
        @test !occursin("data-controller=\"w-preview\"", text(get(c, sn_url(ST.NonPreviewableModel, "edit", np))))
        # TestPreview: test_preview_on_create_clear_preview_data, test_preview_on_edit_clear_preview_data
        for url in (sn_url(ST.PreviewableModel, "preview_on_add"), sn_url(ST.PreviewableModel, "preview_on_edit", single))
            @test ed_pv_json(post(c, url, Dict("text" => "A preview"))) == Dict("is_valid" => true, "is_available" => true)
            r = delete(c, url)
            @test r.status == 200 && ed_pv_json(r) == Dict("success" => true)
            r = get(c, url)
            @test ed_pv_not_available(r)
            @test Juango.getheader(r, "X-Frame-Options") == "SAMEORIGIN"        # (#582: also the "not available" page)
            @test ed_pv_json(post(c, url, Dict("text" => "A preview"))) == Dict("is_valid" => true, "is_available" => true)
            @test Juango.getheader(get(c, url), "X-Frame-Options") == "SAMEORIGIN"
        end
    end
end
