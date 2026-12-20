# The smaller contrib gaps of #560, with Wagtail's tests ported: a task's own action forms (Task.get_form_for_action),
# a rich text image format's own HTML (a Format subclass), WAGTAILIMAGES_IMAGE_FORM_BASE / WAGTAILDOCS_DOCUMENT_FORM_BASE
# (wagtail/images/tests/test_form_overrides.py, wagtail/documents/tests/test_form_overrides.py), sendfile in the image
# and document serve views (wagtail/images/tests/tests.py TestSendFileView), ICO renditions,
# wagtail_update_image_renditions (wagtail/images/tests/test_management_commands.py), fixtree and move_pages
# (wagtail/tests/test_management_commands.py), search_auto_update, MODELSEARCH_BACKENDS, WAGTAILIMAGES_USAGE_PAGE_SIZE,
# WAGTAIL_DATE_FORMAT / WAGTAIL_DATETIME_FORMAT / WAGTAIL_TIME_FORMAT and start_cms_project.
# julia --project=test lib/JuangoCMS/test/cms_contrib_gaps.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsContribGapsTests
using Juango, JuangoCMS
"A task whose approve action asks for a rating as well as a comment, and whose reject action asks for nothing."
@model struct GtRatingTask <: CMSTask
    Meta(app_label = "cmstests", table = "cmstests_gtratingtask")
end
gt_rating_form(; data = nothing) = Juango.Form(Pair{Symbol,Any}[:comment => Juango.CharField(required = false), :rating => Juango.IntegerField()]; data)
JuangoCMS.get_form_for_action(::GtRatingTask, action) = action == "approve" ? gt_rating_form : action == "reject" ? nothing : task_state_comment_form
"A rich text image format with a caption (a Wagtail Format subclass overriding image_to_html)."
struct GtCaptionedFormat <: AbstractImageFormat
    name::String
    label::String
    classname::Union{Nothing,String}
    filter_spec::String
end
JuangoCMS.image_to_html(f::GtCaptionedFormat, img, alt_text, extra = nothing) =
    "<figure>" * default_image_to_html(f, img, alt_text, extra) * "<figcaption>" * Juango.escape_html(alt_text) * "</figcaption></figure>"
"A page type the search index isn't updated for when saved (search_auto_update = False)."
@model struct GtQuietPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_gtquietpage")
end
JuangoCMS.search_auto_update(::Type{GtQuietPage}) = false
"A search backend recording what it's given."
struct GtRecordingBackend <: JuangoCMS.SearchBackend
    params::Any
end
const GT_ADDED = Any[]
JuangoCMS.needs_indexing(::GtRecordingBackend) = true
JuangoCMS.add_object!(::GtRecordingBackend, obj) = (push!(GT_ADDED, obj); nothing)
JuangoCMS.delete_object!(::GtRecordingBackend, obj) = nothing
end # module CmsContribGapsTests
const GT = CmsContribGapsTests

redirect_stdout(devnull) do
    ms = Any[GT.GtRatingTask, GT.GtQuietPage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, Any[GT.GtQuietPage])
end

gt_png(w = 640, h = 480) = UploadedFile("test.png", JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(w, h, (255, 255, 255, 255))); content_type = "image/png")
gt_image(; title = "Test image", kw...) = create(Image; title, file = gt_png(), kw...)
"A Wagtail TestCase without the page fixture: the cms app and its root collection."
gt_img_block(f; kw...) = cms_block(; fixture = false, kw...) do
    Juango.add_root!(Collection; name = "Root")
    f()
end
"A form's field by name (a Juango form's `fields` is a list)."
gt_field(form, name) = only(filter(f -> f.name === name, form.fields))
gt_has(form, name) = any(f -> f.name === name, form.fields)
gt_run(name, args...; kw...) = (io = IOBuffer(); call_command(name, args...; stdout = io, kw...); String(take!(io)))

@testset "Task.get_form_for_action" begin
    cms_block() do
        t = create(GT.GtRatingTask; name = "Rate it")
        base = get(objects(JuangoCMS.CMSTask); id = t.id)        # (as the workflow has it: the base task)
        @test get_form_for_action(base, "approve") === GT.gt_rating_form
        @test get_form_for_action(base, "reject") === nothing
        @test get_form_for_action(base, "other") === task_state_comment_form
        g = create(GroupApprovalTask; name = "Groups")
        @test get_form_for_action(get(objects(JuangoCMS.CMSTask); id = g.id), "approve") === task_state_comment_form
        f = get_form_for_action(base, "approve")(; data = Dict("comment" => "", "rating" => "4"))
        @test Juango.is_valid(f)
        @test Dict(JuangoCMS.task_action_form_data(f)) == Dict(:comment => "", :rating => 4)
        @test !Juango.is_valid(get_form_for_action(base, "approve")(; data = Dict("comment" => "x")))
    end
end

@testset "rich text image formats: a format type's own HTML (Format subclasses)" begin
    gt_img_block() do
        img = gt_image()
        f = GT.GtCaptionedFormat("captioned", "Captioned", "richtext-image", "width-100")
        register_image_format!(f)
        try
            @test get_image_format("captioned") === f
            html = expand_db_html("<embed embedtype=\"image\" id=\"$(img.id)\" format=\"captioned\" alt=\"A caption &amp; more\"/>")
            @test startswith(html, "<figure><img ") && occursin("class=\"richtext-image\"", html) && occursin("width=\"100\"", html)
            @test endswith(html, "<figcaption>A caption &amp; more</figcaption></figure>")
            # (the default format is unchanged)
            @test startswith(expand_db_html("<embed embedtype=\"image\" id=\"$(img.id)\" format=\"left\" alt=\"x\"/>"), "<img ")
        finally
            unregister_image_format!("captioned")
        end
    end
end

@testset "wagtail test_form_overrides: WAGTAILIMAGES_IMAGE_FORM_BASE, WAGTAILDOCS_DOCUMENT_FORM_BASE" begin
    gt_img_block() do
        # test_get_image_base_form / test_get_image_form_widgets
        @test get_image_base_form().name == "BaseImageForm" && get_document_base_form().name == "BaseDocumentForm"
        form = image_form(Image)
        @test gt_field(form, :tags).widget isa JuangoCMS.AdminTagWidget
        @test gt_field(form, :focal_point_x).widget isa Juango.HiddenInput
        # test_overridden_base_form / test_get_overridden_image_form_widgets (AlternateImageForm)
        overridden = Juango.Textarea(Dict("class" => "overridden"))
        alt = AdminFormClass(; name = "AlternateImageForm", extra_fields = [:form_only_field => Juango.Field(:datetime; null = true, blank = true)],
                             widgets = Dict(:tags => overridden, :file => overridden, :form_only_field => AdminDateTimeInput()),
                             clean = form -> occursin("draft", lowercase(something(get(form.cleaned_data, :title, ""), ""))) &&
                                             throw(ValidationError("No drafts, please")))
        override_settings(; WAGTAILIMAGES_IMAGE_FORM_BASE = alt, WAGTAILDOCS_DOCUMENT_FORM_BASE = alt) do
            @test get_image_base_form() === alt && get_document_base_form() === alt
            for form in (image_form(Image), document_form(Document))
                @test gt_field(form, :tags).widget isa Juango.Textarea && gt_field(form, :tags).widget.attrs["class"] == "overridden"
                @test gt_field(form, :file).widget isa Juango.Textarea && gt_field(form, :file).widget.attrs["class"] == "overridden"
                @test gt_has(form, :form_only_field) && gt_field(form, :form_only_field).widget isa Juango.DateTimeInput
            end
            @test gt_field(image_form(Image), :focal_point_x).widget isa Juango.HiddenInput
            # (its clean runs after the form's own)
            f = image_form(Image; data = Dict("title" => "A draft", "collection" => string(get_first_root_node(Collection).id)),
                           files = Dict("file" => gt_png()))
            @test !Juango.is_valid(f) && "No drafts, please" in Juango.non_field_errors(f)
            f = image_form(Image; data = Dict("title" => "Final", "collection" => string(get_first_root_node(Collection).id)),
                           files = Dict("file" => gt_png()))
            @test Juango.is_valid(f)
        end
        @test !gt_has(image_form(Image), :form_only_field)
    end
end

@testset "wagtail TestSendFileView, document sendfile" begin
    dummy(req, path; kw...) = HttpResponse("Dummy backend response")
    urls = vcat(Any[image_serve_urls(; name = "wagtailimages_sendfile", prefix = "sendfile/", action = "sendfile")...,
                    image_serve_urls(; name = "wagtailimages_sendfile_dummy", prefix = "sendfile-dummy/", action = "sendfile", backend = dummy)...],
                CMS_URLCONF)
    cms_block(; ROOT_URLCONF = urls) do
        img = gt_image()
        sig = JuangoCMS.generate_signature(img.id, "fill-800x600")
        c = Client()
        # test_sendfile_nobackend (served by Juango)
        r = get(c, reverse_url("wagtailimages_sendfile"; signature = sig, image_id = img.id, filter_spec = "fill-800x600"))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "image/png"
        @test Juango.getheader(r, "Content-Security-Policy") == "default-src 'none'" && Juango.getheader(r, "X-Content-Type-Options") == "nosniff"
        # test_sendfile_dummy_backend
        r = get(c, reverse_url("wagtailimages_sendfile_dummy"; signature = sig, image_id = img.id, filter_spec = "fill-800x600"))
        @test r.status == 200 && text(r) == "Dummy backend response"
        @test Juango.getheader(r, "Content-Security-Policy") == "default-src 'none'" && Juango.getheader(r, "X-Content-Type-Options") == "nosniff"
        # (the web server's: X-Sendfile and X-Accel-Redirect)
        override_settings(; SENDFILE_BACKEND = :x_sendfile) do
            r = get(c, reverse_url("wagtailimages_sendfile"; signature = sig, image_id = img.id, filter_spec = "fill-800x600"))
            @test r.status == 200 && isempty(r.body) && isfile(Juango.getheader(r, "X-Sendfile"))
            doc = create(Document; title = "Report", file = UploadedFile("report.txt", Vector{UInt8}("hello")))
            r = get(c, reverse_url("wagtaildocs_serve"; document_id = doc.id, document_filename = doc.filename))
            @test r.status == 200 && endswith(Juango.getheader(r, "X-Sendfile"), ".txt") && occursin("attachment", Juango.getheader(r, "Content-Disposition"))
            @test Juango.getheader(r, "X-Content-Type-Options") == "nosniff"
        end
        override_settings(; SENDFILE_BACKEND = :x_accel_redirect, SENDFILE_ROOT = CMS_MEDIA, SENDFILE_URL = "/protected") do
            r = get(c, reverse_url("wagtailimages_sendfile"; signature = sig, image_id = img.id, filter_spec = "fill-800x600"))
            @test r.status == 200 && startswith(Juango.getheader(r, "X-Accel-Redirect"), "/protected/images/")
        end
        @test_throws Juango.ImproperlyConfigured sendfile_response(nothing, @__FILE__; backend = :nope)
    end
end

@testset "ICO renditions (format-ico)" begin
    gt_img_block() do
        img = gt_image()
        r = get_rendition(img, "format-ico")
        b = JuangoCMS.image_bytes(r)
        @test JuangoCMS.Imaging.image_format(b) === :ico && endswith(r.file.name, ".ico")
        @test reinterpret(UInt16, b[5:6])[1] == 7            # (16, 24, 32, 48, 64, 128 and 256 pixels)
        small = JuangoCMS.Imaging.save_as_ico(JuangoCMS.Imaging.Raster(20, 10, (0, 0, 0, 255)))
        @test reinterpret(UInt16, small[5:6])[1] == 1 && small[7] == 20 && small[8] == 10
        @test JuangoCMS.Imaging.save_as(JuangoCMS.Imaging.Raster(4, 4, (0, 0, 0, 255)), "ico")[1:4] == UInt8[0, 0, 1, 0]
    end
end

@testset "wagtail TestUpdateImageRenditions" begin
    gt_img_block() do
        # test_progress_bar
        @test join(rendition_progress_bar(i, 10)[1] for i in 1:10) == join([
            "Progress: [---->                                             ] 10%",
            "Progress: [--------->                                        ] 20%",
            "Progress: [-------------->                                   ] 30%",
            "Progress: [------------------->                              ] 40%",
            "Progress: [------------------------>                         ] 50%",
            "Progress: [----------------------------->                    ] 60%",
            "Progress: [---------------------------------->               ] 70%",
            "Progress: [--------------------------------------->          ] 80%",
            "Progress: [-------------------------------------------->     ] 90%",
            "Progress: [------------------------------------------------->] 100%"])
        @test rendition_progress_bar(10, 10)[2] == "\n" && rendition_progress_bar(1, 10)[2] == "\r"
        # test_exits_early_for_no_renditions
        @test gt_run("wagtail_update_image_renditions") == "No image renditions found.\n"
        @test gt_run("wagtail_update_image_renditions"; purge_only = true) == "No image renditions found.\n"
        img = gt_image()
        get_rendition(img, "width-100")
        R = JuangoCMS.rendition_model(Image)
        # test_image_renditions
        @test gt_run("wagtail_update_image_renditions") ==
              "Regenerating 1 rendition(s)\nProgress: [------------------------------------------------->] 100%\nSuccessfully processed 1 rendition(s)\n"
        @test count(objects(R)) == 1
        # test_image_renditions_with_purge_only
        @test gt_run("wagtail_update_image_renditions", "--purge-only") ==
              "Purging 1 rendition(s)\nProgress: [------------------------------------------------->] 100%\nSuccessfully processed 1 rendition(s)\n"
        @test count(objects(R)) == 0
    end
end

@testset "wagtail TestFixTreeCommand, TestMovePagesCommand" begin
    fix(; kw...) = gt_run("fixtree"; interactive = false, kw...)
    badly_delete(p) = delete!(filter(objects(Page); id = p.id))       # (the row alone: numchild left, orphans behind)
    # test_fixes_numchild
    cms_block() do
        home = page_at("/home/")
        old = home.numchild
        update!(filter(objects(Page); id = home.id); numchild = 12345)
        @test get(objects(Page); id = home.id).numchild == 12345
        out = fix()
        @test get(objects(Page); id = home.id).numchild == old
        @test occursin("Incorrect numchild value found for pages: [$(home.id)]", out) && occursin("All problems fixed.", out)
        @test occursin("No problems found.", fix())
    end
    # test_fixes_depth
    cms_block() do
        home = page_at("/home/")
        old = home.depth
        update!(filter(objects(Page); id = home.id); depth = 12345)
        root = get_first_root_node(Collection)
        update!(filter(objects(Collection); id = root.id); depth = 42)
        fix()
        @test get(objects(Page); id = home.id).depth == old
        @test get(objects(Collection); id = root.id).depth == 1
    end
    # test_detects_orphans
    cms_block() do
        events = page_at("/home/events/")
        christmas = page_at("/home/events/christmas/")
        badly_delete(events)
        @test exists(filter(objects(Page); id = christmas.id))
        out = fix()
        @test occursin("Incorrect numchild value found for pages: [2]", out)
        @test occursin("Orphaned pages found: [4, 5, 6, 9, 13, 15]", out)
        @test exists(filter(objects(Page); id = christmas.id))
    end
    # test_deletes_orphans
    cms_block() do
        events = page_at("/home/events/")
        christmas = page_at("/home/events/christmas/")
        badly_delete(events)
        out = fix(; delete_orphans = true)
        @test occursin("Incorrect numchild value found for pages: [2]", out)
        @test occursin("7 orphaned pages deleted.", out)
        @test !exists(filter(objects(Page); id = christmas.id))
        @test all(isempty, Juango.find_problems(Page))
    end
    # test_remove_path_holes
    cms_block() do
        events = page_at("/home/events/")
        first_child = get(objects(Page); path = events.path * "0001")
        delete_page!(first_child)
        @test !exists(filter(objects(Page); path = events.path * "0001"))
        fix(; full = true)
        events = page_at("/home/events/")
        @test exists(filter(objects(Page); path = events.path * "0001"))
        @test all(isempty, Juango.find_problems(Page))
    end
    # test_move_pages
    cms_block() do
        events, about = page_at("/home/events/"), page_at("/home/about-us/")
        ids = [p.id for p in get_children(events)]
        @test !isempty(ids)
        out = gt_run("move_pages", string(events.id), string(about.id))
        @test startswith(out, "Moving $(length(ids)) pages from \"Events\" to \"About us\"") && endswith(out, "Done\n")
        @test all(id -> get_parent(get(objects(Page); id = id)).id == about.id, ids)
    end
end

@testset "search_auto_update, MODELSEARCH_BACKENDS, rebuild_modelsearch_index" begin
    backends = Dict("default" => Dict("BACKEND" => params -> GT.GtRecordingBackend(params)))
    @test search_auto_update(CT.EventPage) && !search_auto_update(GT.GtQuietPage)
    cms_block(; MODELSEARCH_BACKENDS = backends) do
        @test JuangoCMS.get_search_backend() isa GT.GtRecordingBackend
        empty!(GT.GT_ADDED)
        home = page_at("/home/")
        add_child!(home, GT.GtQuietPage(; title = "Quiet", slug = "quiet"))
        @test !any(o -> o isa GT.GtQuietPage, GT.GT_ADDED)
        add_child!(home, CT.SimplePage(; title = "Loud", slug = "loud", content = "hello"))
        @test any(o -> o isa CT.SimplePage, GT.GT_ADDED)
        # (WAGTAILSEARCH_BACKENDS wins)
        override_settings(; WAGTAILSEARCH_BACKENDS = Dict("default" => Dict("BACKEND" => "database"))) do
            @test !(JuangoCMS.get_search_backend() isa GT.GtRecordingBackend)
        end
    end
    @test haskey(Juango.DECLARED_COMMANDS, "rebuild_modelsearch_index") && haskey(Juango.DECLARED_COMMANDS, "wagtail_update_index")
end

@testset "WAGTAILIMAGES_USAGE_PAGE_SIZE" begin
    cms_block() do
        c = Client(); cms_login(c)
        img = gt_image()
        r = get(c, reverse_url("cmsadmin:images_usage"; image_id = img.id))
        @test r.status == 200 && r.context["paginator"].per_page == 20
        override_settings(; WAGTAILIMAGES_USAGE_PAGE_SIZE = 5) do
            r = get(c, reverse_url("cmsadmin:images_usage"; image_id = img.id))
            @test r.status == 200 && r.context["paginator"].per_page == 5
        end
    end
end

@testset "wagtail TestAdminDateInput / TestAdminDateTimeInput: WAGTAIL_DATE_FORMAT, WAGTAIL_DATETIME_FORMAT, WAGTAIL_TIME_FORMAT" begin
    @test AdminDateInput().format == "%Y-%m-%d" && AdminDateInput().attrs["autocomplete"] == "off"
    @test AdminDateTimeInput().format == "%Y-%m-%d %H:%M" && AdminTimeInput().format == "%H:%M"
    @test AdminDateInput(Dict("class" => "x"); format = "%d.%m.%Y").format == "%d.%m.%Y"
    cms_block(; WAGTAIL_DATE_FORMAT = "%d.%m.%Y", WAGTAIL_DATETIME_FORMAT = "%d.%m.%Y. %H:%M", WAGTAIL_TIME_FORMAT = "%H:%M") do
        @test AdminDateInput().format == "%d.%m.%Y" && AdminDateTimeInput().format == "%d.%m.%Y. %H:%M"
        form = page_form(CT.EventPage; for_user = nothing).form
        w = gt_field(form, :date_from).widget
        @test w isa Juango.DateInput && w.format == "%d.%m.%Y"
        html = string(Juango.__html__(Juango.BoundField(form, gt_field(form, :date_from))))
        @test occursin("autocomplete=\"off\"", html)
        f = page_form(CT.EventPage; for_user = nothing, data = Dict("title" => "E", "slug" => "e", "date_from" => "25.12.2026", "audience" => "public",
                                                                     "location" => "x", "cost" => "free")).form
        Juango.is_valid(f)
        @test !haskey(f.errors, :date_from) && f.cleaned_data[:date_from] == Date(2026, 12, 25)
    end
    # (without the settings: the browser's own date input, as before)
    cms_block() do
        @test gt_field(page_form(CT.EventPage; for_user = nothing).form, :date_from).widget === nothing
    end
end

@testset "start_cms_project (wagtail start)" begin
    dir = mktempdir()
    root = redirect_stdout(devnull) do
        start_cms_project("mysite"; dir, develop = false)
    end
    @test root == joinpath(dir, "mysite")
    for f in ("manage.jl", "project.jl", "settings.jl", "models.jl", "urls.jl", "views.jl", "templates/base.html",
              "templates/home/home_page.html", "templates/search/search.html", "templates/404.html", "templates/500.html")
        @test isfile(joinpath(root, f))
    end
    @test !isfile(joinpath(root, "templates", "home.html"))
    @test occursin("\"cms\"", read(joinpath(root, "settings.jl"), String)) && occursin("mysite", read(joinpath(root, "settings.jl"), String))
    @test occursin("@model struct HomePage <: Page", read(joinpath(root, "models.jl"), String))
    @test occursin("cms_urls()", read(joinpath(root, "urls.jl"), String))
    @test occursin("JuangoCMS", read(joinpath(root, "Project.toml"), String))
    @test !occursin("SECRET_VALUE", read(joinpath(root, "project.jl"), String))
    # (the templates parse)
    for f in ("templates/base.html", "templates/500.html")
        @test Template(read(joinpath(root, f), String)) isa Template
    end
end
