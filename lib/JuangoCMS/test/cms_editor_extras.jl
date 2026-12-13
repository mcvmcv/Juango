# Leftovers of the editor (#439): a RichText value saved in a RichTextField (it failed on MySQL). Helpers are named pv_.
# julia --project=test lib/JuangoCMS/test/cms_editor_extras.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module PvEditorTests
using Juango, JuangoCMS
"A model with a rich text field (the RichText value's bug)."
@model struct PvRichNote
    body = RichTextField(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_pv_richnote")
end
end # module PvEditorTests

redirect_stdout(devnull) do
    ms = Any[PvEditorTests.PvRichNote]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "RichTextField takes a RichText value" begin
    cms_block(; fixture = false) do
        T = PvEditorTests.PvRichNote
        # (saved: its stored HTML, not the front-end HTML it shows as)
        n = create(T; body = RichText("<p>Hello <a linktype=\"page\" id=\"1\">world</a></p>"))
        @test get(objects(T); pk = n.pk).body == "<p>Hello <a linktype=\"page\" id=\"1\">world</a></p>"
        n.body = RichText("<p>Changed</p>")
        save!(n)
        @test get(objects(T); pk = n.pk).body == "<p>Changed</p>"
        # (looked up by one)
        @test count(filter(objects(T); body = RichText("<p>Changed</p>"))) == 1
        @test count(filter(objects(T); body__contains = "Changed")) == 1
        # (a string still works)
        n.body = "<p>Plain</p>"
        save!(n)
        @test get(objects(T); pk = n.pk).body == "<p>Plain</p>"
    end
end
