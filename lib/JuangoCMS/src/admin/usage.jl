# Usage (Wagtail's wagtail.admin.views.generic.usage and wagtailadmin/shared/usage_summary.html): where an object is used,
# from the reference index (reference_index.jl), and the summary the delete views show ("This image is referenced 2
# times", and whether a reference prevents deleting it).

"""
    usage_rows(req, groups) -> Vector{Dict}

The rows of a usage listing (Wagtail's UsageView.get_table): for each `(object, references)`, its label (the object, or
"(Private page)" when the user may not edit it), its edit URL, its type (the references' model's verbose name) and the
references.
"""
function usage_rows(req, groups)
    finder = AdminURLFinder(req.user)
    rows = Any[]
    for (obj, refs) in groups
        edit_url = get_edit_url(finder, obj)
        vn = string(modelmeta(typeof(obj)).verbose_name)
        push!(rows, Dict{String,Any}("object" => obj, "references" => refs, "edit_url" => edit_url,
                                     "label" => edit_url === nothing ? fmt("(Private %(object)s)", (; object = vn)) : string(obj),
                                     "edit_link_title" => edit_url === nothing ? nothing : fmt("Edit this %(object)s", (; object = vn)),
                                     "type" => uppercasefirst(reference_model_name(refs[1]))))
    end
    rows
end

"""
    render_usage_view(req, obj; usage_url, title = string(obj), edit_url = nothing, breadcrumbs = Any[], header_icon = "", per_page = 20)

An object's usage page (Wagtail's UsageView): the objects referring to it, `per_page` a page (an image's:
`WAGTAILIMAGES_USAGE_PAGE_SIZE`), with the field each reference is in
(`?describe_on_delete=1`: and what deleting the object does to it).
"""
function render_usage_view(req, @nospecialize(obj); usage_url, title = string(obj), edit_url = nothing, breadcrumbs = Any[],
                           header_icon = "", per_page::Integer = 20)
    describe = !isempty(get(req.GET, "describe_on_delete", ""))
    paginator = Juango.Paginator(get_grouped_references_to(obj), per_page)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    q(n) = usage_url * "?" * join(vcat(describe ? ["describe_on_delete=1"] : String[], ["p=$n"]), "&")
    render_admin(req, "shared/usage.html", gettext("Usage"); object = obj, subtitle = title, rows = usage_rows(req, page_obj.object_list),
                 page_obj = page_obj, paginator = paginator, describe_on_delete = describe, edit_url = edit_url,
                 header_icon = header_icon, breadcrumbs = breadcrumbs,
                 page_links = Any[Dict("number" => n, "url" => q(n), "current" => n == page_obj.number) for n in 1:paginator.num_pages],
                 prev_url = page_obj.has_previous ? q(page_obj.number - 1) : nothing,
                 next_page_url = page_obj.has_next ? q(page_obj.number + 1) : nothing)
end

"""
    usage_summary(obj, usage_url) -> NamedTuple

What a delete view shows of an object's usage (Wagtail's DeleteView context): `usage_url` (with `?describe_on_delete=1`),
`usage_count` (the objects referring to it), `is_protected` and the model's verbose name, for
`cms/admin/shared/usage_summary.html`.
"""
function usage_summary(@nospecialize(obj), usage_url)
    g = get_grouped_references_to(obj)
    (; usage_url = usage_url * "?describe_on_delete=1", usage_count = length(g), is_protected = g.is_protected,
       usage_model_name = string(modelmeta(typeof(obj)).verbose_name))
end
