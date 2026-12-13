# JuangoCMS's precompile workload: what doesn't need a database (page types' names, templates, tree paths).
function cms_precompile_workload()
    camelcase_to_underscore("BlogIndexPage")
    page_option(Page, :template, nothing); is_page_model(Page); is_creatable(Page)
    descendant_of_q(Page(; title = "x", path = "00010001", depth = 2); inclusive = true)
    ancestor_of_q(Page(; title = "x", path = "00010001", depth = 2))
    # a stream of the common blocks: read as stored, cleaned, written back, shown, searched
    sb = StreamBlock([:heading => CharBlock(), :paragraph => RichTextBlock(), :quote => BlockQuoteBlock(),
                      :person => StructBlock([:name => CharBlock(), :age => IntegerBlock(required = false)]),
                      :items => ListBlock(CharBlock()), :html => RawHTMLBlock()])
    v = to_python(sb, Any[Dict{String,Any}("type" => "heading", "value" => "Hi", "id" => "1"),
                          Dict{String,Any}("type" => "paragraph", "value" => "<p>x <a href=\"#a\">a</a></p>", "id" => "2"),
                          Dict{String,Any}("type" => "person", "value" => Dict{String,Any}("name" => "A", "age" => 3), "id" => "3"),
                          Dict{String,Any}("type" => "items", "value" => Any["a"], "id" => "4")])
    c = Juango.clean(sb, v)
    get_prep_value(sb, c); get_searchable_content(sb, c)
    Juango.__html__(c)
    try
        Juango.clean(sb, Any[("heading", "")])
    catch e
        e isa BlockValidationError || rethrow()
        error_json(e)
    end
    # images: the codecs, resizing and filter specs on a small picture
    r = Imaging.Raster(32, 24, (200, 100, 50, 255))
    for b in (Imaging.save_as_png(r), Imaging.save_as_jpeg(r; progressive = false), Imaging.save_as_jpeg(r), Imaging.save_as_gif(r))
        Imaging.resize(Imaging.auto_orient(Imaging.open_image(b)), (16, 12))
    end
    for b in (Imaging.save_as_webp(r), Imaging.save_as_webp(r; lossless = true))
        Imaging.open_image(b)
    end
    filter_operations(ImageFilter("fill-16x16-c50|format-jpeg|jpegquality-60|bgcolor-fff"))
    expand_spec("width-{100,200}")
    nothing
end

@setup_workload begin
    @compile_workload begin
        cms_precompile_workload()
    end
end
