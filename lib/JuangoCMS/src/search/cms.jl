# What pages, images and documents index (Wagtail's `Page.search_fields`, `AbstractImage.search_fields`,
# `AbstractDocument.search_fields`). Page types index Page's fields unless they declare their own:
#
#     JuangoCMS.search_fields(::Type{BlogPage}) = vcat(search_fields(Page), [SearchField(:body)])
#
# (Wagtail's Page also filters on `locale` and `translation_key`: JuangoCMS's pages have no locales.)

search_fields(::Type{Page}) = IndexDef[
    SearchField(:title; boost = 2), AutocompleteField(:title), FilterField(:title), FilterField(:id), FilterField(:live),
    FilterField(:owner), FilterField(:content_type), FilterField(:path), FilterField(:depth), FilterField(:locked),
    FilterField(:first_published_at), FilterField(:last_published_at), FilterField(:latest_revision_created_at),
    FilterField(:show_in_menus), FilterField(:locale), FilterField(:translation_key)]

"A page type's indexed pages are its own, not its subtypes' (each indexed as its specific page): Wagtail's `Page.get_indexed_objects`."
page_indexed_objects(@nospecialize(T::Type)) = filter(default_indexed_objects(T); content_type = Juango.get_for_model(T))

"A page is indexed as its specific page, or not yet when that isn't saved (Wagtail's `Page.get_indexed_instance`)."
function indexed_instance(p::Page)
    try
        specific(p)
    catch e
        e isa DoesNotExist || rethrow()
        nothing
    end
end

search_fields(::Type{<:AbstractImage}) = IndexDef[
    FilterField(:collection), SearchField(:title; boost = 10), AutocompleteField(:title), FilterField(:title),
    SearchField(:description), AutocompleteField(:description),
    RelatedFields(:tags, [SearchField(:name; boost = 10), AutocompleteField(:name)]),
    FilterField(:uploaded_by_user), FilterField(:created_at), FilterField(:id)]

search_fields(::Type{<:AbstractDocument}) = IndexDef[
    FilterField(:collection), SearchField(:title; boost = 10), AutocompleteField(:title), FilterField(:id), FilterField(:title),
    RelatedFields(:tags, [SearchField(:name; boost = 10), AutocompleteField(:name)]),
    FilterField(:uploaded_by_user), FilterField(:created_at)]

"""
    specific(results::SearchResults) -> Vector

The pages of search results as their specific pages (Wagtail's `.specific().search(...)`), with their score
(`annotate_score`) when the results have one.
"""
function specific(r::SearchResults)
    out = Any[]
    for p in r
        s = specific(p)
        if r.score_field !== nothing && s !== p
            instance_cache(s)[r.score_field] = getproperty(p, r.score_field)
        end
        push!(out, s)
    end
    out
end

"""
    search_filter(qs, q; autocomplete = false) -> QuerySet

The listing's queryset narrowed to the objects a search for `q` finds (the editor's listings and choosers: Wagtail's
`.search(q)` / `.autocomplete(q)`), still a queryset to filter, order and paginate. The search is the default
backend's over the model's indexed objects; a model that isn't indexed is matched by its title (`icontains`).
"""
Base.@nospecializeinfer function search_filter(@nospecialize(qs::QuerySet), q::AbstractString; autocomplete::Bool = false)
    T = Juango.model_of(qs)
    class_is_indexed(T) || return filter(qs; title__icontains = q)
    base = objects(T)
    r = autocomplete ? Juango.autocomplete(base, q; order_by_relevance = false) : search(base, q; order_by_relevance = false)
    filter(qs; pk__in = Any[o.pk for o in r])
end
