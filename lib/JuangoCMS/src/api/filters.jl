# The REST API's filters (Wagtail's wagtail.api.v2.filters): each takes the queryset and the view and returns the
# queryset narrowed by the request's query parameters. An endpoint lists its own in `filter_backends(Endpoint)`.

"""
`?title=James Joyce`: exact matches on the model's API fields (Wagtail's `FieldsFilter`), booleans and integers
parsed; `?tags=a,b` the objects with all those tags.
"""
function fields_filter(@nospecialize(qs), view)
    T = qs_model(qs)
    fields = Set(get_available_fields(view_endpoint(view), T; db_fields_only = true))
    delete!(fields, "locale")                      # (it has a filter of its own)
    req = view.request
    for field_name in collect(keys(req.GET))
        field_name in fields || continue
        value = get(req.GET, field_name, "")
        mf = api_model_field(T, field_name)
        field = mf !== nothing && mf[1] === :field ? mf[2] : nothing
        v = try
            if mf !== nothing && mf[1] === :pk
                mf[2] === :uuid ? value : py_int(value)
            elseif field !== nothing && field.kind === :bool
                parse_boolean(value)
            elseif field !== nothing && (field.kind in Juango.INT_KINDS || field.kind in (:auto, :intauto))
                py_int(value)
            elseif field !== nothing && field.kind in (:fk, :o2o)
                target = api_model_field(Juango.related_model(field), "id")
                target === nothing ? value : target[1] === :pk ? (target[2] === :uuid ? value : py_int(value)) :
                    (target[2].kind in Juango.INT_KINDS || target[2].kind in (:auto, :intauto)) ? py_int(value) : value
            else
                value
            end
        catch e
            e isa ArgumentError || rethrow()
            throw(BadRequestError("field filter error. '$value' is not a valid value for $field_name ($(e.msg))"))
        end
        occursin('\0', string(v)) && throw(BadRequestError("field filter error. null characters are not allowed for $field_name"))
        if mf !== nothing && mf[1] === :tags
            for tag in split(string(v), ",")
                qs = filter(qs, Q(; Symbol(field_name, "__tag__name") => String(tag)))
            end
            view.filtered_by_tag = true            # (searching and filtering by tag at once isn't supported)
        else
            qs = filter(qs, Q(; Symbol(field_name) => v))
        end
    end
    qs
end

"Python's int() of a query parameter, with its message."
function py_int(s::AbstractString)
    v = tryparse(Int, strip(s))
    v === nothing && throw(ArgumentError("invalid literal for int() with base 10: '$s'"))
    v
end

"`?order=title,-id` (Wagtail's `OrderingFilter`): by the model's API fields; `?order=random` at random."
function ordering_filter(@nospecialize(qs), view)
    req = view.request
    order_param = get(req.GET, "order", "")
    isempty(order_param) && return qs
    order_by_list = String.(split(order_param, ","))
    if "random" in order_by_list
        length(order_by_list) > 1 && throw(BadRequestError("random ordering cannot be combined with other fields"))
        haskey(req.GET, "offset") && throw(BadRequestError("random ordering with offset is not supported"))
        return order_by(qs, "?")
    end
    allowed = get_available_fields(view_endpoint(view), qs_model(qs); db_fields_only = true)
    for f in order_by_list
        lstrip(f, '-') in allowed || throw(BadRequestError("cannot order by '$f' (unknown field)"))
    end
    try
        order_by(qs, order_by_list...)
    catch e
        e isa Juango.LookupError || rethrow()
        throw(BadRequestError("cannot order by '$order_param' (invalid field)"))
    end
end

"`?search=James Joyce` (Wagtail's `SearchFilter`), with `?search_operator=and|or`: the search backend's results."
function api_search_filter(@nospecialize(qs), view)
    req = view.request
    haskey(req.GET, "search") || return qs
    get(settings, :WAGTAILAPI_SEARCH_ENABLED, true) === true || throw(BadRequestError("search is disabled"))
    view.filtered_by_tag && throw(BadRequestError("filtering by tag with a search query is not supported"))
    query = get(req.GET, "search", "")
    operator = get(req.GET, "search_operator", nothing)
    order_by_relevance = !haskey(req.GET, "order")
    b = get_search_backend()
    try
        search(b, query, qs; operator = operator, order_by_relevance = order_by_relevance)
    catch e
        e isa FilterFieldError && throw(BadRequestError("cannot filter by '$(e.field_name)' while searching (field is not indexed)"))
        e isa OrderByFieldError && throw(BadRequestError("cannot order by '$(e.field_name)' while searching (field is not indexed)"))
        rethrow()
    end
end

"The page `?<param>=` names, from the base queryset (`root` is the site's root page when `allow_root`)."
function api_filter_page(view, param, not_int_message, missing_message; allow_root::Bool = true)
    raw = get(view.request.GET, param, "")
    id = tryparse(Int, raw)
    if id === nothing || id < 0
        allow_root && raw == "root" && return get_root_page(view)
        throw(BadRequestError(not_int_message))
    end
    p = first(filter(get_base_queryset(view), Q(id = id)))
    p === nothing && throw(BadRequestError(missing_message))
    p
end

"`?child_of=5` or `?child_of=root` (Wagtail's `ChildOfFilter`): the children of a page."
function child_of_filter(@nospecialize(qs), view)
    haskey(view.request.GET, "child_of") || return qs
    parent_page = api_filter_page(view, "child_of", "child_of must be a positive integer", "parent page doesn't exist")
    view.filtered_by_child_of = parent_page        # (the admin's explorer passes it to its hooks)
    child_of(qs, parent_page)
end

"`?ancestor_of=10` (Wagtail's `AncestorOfFilter`): the ancestors of a page."
function ancestor_of_filter(@nospecialize(qs), view)
    haskey(view.request.GET, "ancestor_of") || return qs
    p = api_filter_page(view, "ancestor_of", "ancestor_of must be a positive integer", "descendant page doesn't exist"; allow_root = false)
    ancestor_of(qs, p)
end

"`?descendant_of=6` or `?descendant_of=root` (Wagtail's `DescendantOfFilter`): the pages below a page."
function descendant_of_filter(@nospecialize(qs), view)
    haskey(view.request.GET, "descendant_of") || return qs
    view.filtered_by_child_of === nothing || throw(BadRequestError("filtering by descendant_of with child_of is not supported"))
    p = api_filter_page(view, "descendant_of", "descendant_of must be a positive integer", "ancestor page doesn't exist")
    descendant_of(qs, p)
end

"`?translation_of=2` (Wagtail's `TranslationOfFilter`): the translations of a page."
function translation_of_filter(@nospecialize(qs), view)
    haskey(view.request.GET, "translation_of") || return qs
    p = api_filter_page(view, "translation_of", "translation_of must be a positive integer", "translation_of page doesn't exist")
    translation_of(qs, p)
end

"`?locale=fr` (Wagtail's `LocaleFilter`): the pages in a locale; 404 for a locale that doesn't exist."
function locale_filter(@nospecialize(qs), view)
    haskey(view.request.GET, "locale") || return qs
    code = get(view.request.GET, "locale", "")
    locale = first(filter(objects(Locale); language_code = code))
    locale === nothing && throw(Http404("No Locale matches the given query."))
    filter(qs, Q(locale = locale.id))
end

qs_model(@nospecialize(qs)) = qs isa QuerySet ? Juango.model_of(qs) : qs.model
