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
    nothing
end

@setup_workload begin
    @compile_workload begin
        cms_precompile_workload()
    end
end
