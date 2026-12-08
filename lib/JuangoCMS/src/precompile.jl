# JuangoCMS's precompile workload: what doesn't need a database (page types' names, templates, tree paths).
function cms_precompile_workload()
    camelcase_to_underscore("BlogIndexPage")
    page_option(Page, :template, nothing); is_page_model(Page); is_creatable(Page)
    descendant_of_q(Page(; title = "x", path = "00010001", depth = 2); inclusive = true)
    ancestor_of_q(Page(; title = "x", path = "00010001", depth = 2))
    nothing
end

@setup_workload begin
    @compile_workload begin
        cms_precompile_workload()
    end
end
