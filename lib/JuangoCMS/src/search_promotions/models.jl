# Search promotions (Wagtail's wagtail.contrib.search_promotions): the search terms people used and how often (Query,
# QueryDailyHits), and the pages or links editors recommend for a search term (SearchPromotion, "editor's picks"). An
# app of its own, "cmssearchpromotions" (Wagtail's wagtailsearchpromotions), with its tables and migrations
# (search_promotions/migrations/):
#
#     configure!(INSTALLED_APPS = [..., "cms", "cmssearchpromotions"])
#
#     q = JuangoCMS.get_promotion_query("Moon Ponies")       # "moon ponies", made the first time
#     JuangoCMS.add_query_hit!(q)                             # a search for it today
#     JuangoCMS.get_search_promotions("moon ponies")          # its editor's picks, in order
#     {% load cms_search_promotions_tags %}{% get_search_promotions search_query as picks %}

"""
A search term (Wagtail's search_promotions Query), normalised (`normalise_query_string`: lowercased, its spaces tidied,
at most 255 characters) when it's saved. `query_hits(q)` is how often it was searched for.
"""
@model struct Query
    query_string = CharField(max_length = MAX_QUERY_STRING_LENGTH, unique = true)
    Meta(table = "cmssearchpromotions_query", app_label = "cmssearchpromotions", verbose_name = "query", verbose_name_plural = "queries")
end
Base.show(io::IO, q::Query) = print(io, q.query_string)
Juango.tattr(q::Query, ::Val{:hits}) = query_hits(q)

"How often a search term was searched for on a day (Wagtail's QueryDailyHits)."
@model struct QueryDailyHits
    query = ForeignKey(Query; related_name = :daily_hits, on_delete = :CASCADE, db_index = true)
    date = DateField()
    hits = IntegerField(default = 0)
    Meta(table = "cmssearchpromotions_querydailyhits", app_label = "cmssearchpromotions", unique_together = [(:query, :date)],
         verbose_name = "Query Daily Hits", verbose_name_plural = "Query Daily Hits")
end

"""
A page or external link recommended for a search term (Wagtail's SearchPromotion), in `sort_order`. `p.title` is the
page's title or the link's text, `p.link` the page or the URL.
"""
@model struct SearchPromotion
    query = ForeignKey(Query; related_name = :editors_picks, on_delete = :CASCADE, db_index = true)
    page = ForeignKey(Page; null = true, blank = true, on_delete = :CASCADE, verbose_name = "page",
                      help_text = "Choose an internal page for this promotion")
    external_link_url = URLField(blank = true, verbose_name = "External link URL",
                                 help_text = "Alternatively, use an external link for this promotion")
    external_link_text = CharField(max_length = 200, blank = true, null = true)
    description = TextField(blank = true, verbose_name = "description", help_text = "Applies to internal page or external link")
    sort_order = IntegerField(null = true, blank = true, editable = false)
    Meta(table = "cmssearchpromotions_searchpromotion", app_label = "cmssearchpromotions", ordering = [:sort_order],
         verbose_name = "search promotion")
end
"The promoted page's title, or the external link's text (Wagtail's `SearchPromotion.title`)."
search_promotion_title(p::SearchPromotion) = p.page_id !== nothing ? p.page.title : p.external_link_text
"The promoted page, or the external link's URL (Wagtail's `SearchPromotion.link`)."
search_promotion_link(p::SearchPromotion) = p.page_id !== nothing ? p.page : p.external_link_url
Juango.tattr(p::SearchPromotion, ::Val{:title}) = search_promotion_title(p)
Juango.tattr(p::SearchPromotion, ::Val{:link}) = search_promotion_link(p)
Base.show(io::IO, p::SearchPromotion) = print(io, first(filter(objects(Query); id = p.query_id)), " - ", something(search_promotion_title(p), ""))
"Wagtail's `__repr__`: `SearchPromotion(query=\"...\", page=\"...\")` (or `external link=`)."
search_promotion_repr(p::SearchPromotion) =
    "SearchPromotion(query=\"$(get(objects(Query); id = p.query_id).query_string)\", $(p.page_id !== nothing ? "page" : "external link")=\"$(something(search_promotion_title(p), ""))\")"

"The search term saved normalised (Wagtail's `Query.save`)."
function query_pre_save(sender; instance = nothing, raw::Bool = false, kw...)
    instance isa Query || return nothing
    raw && return nothing
    instance.query_string = normalise_query_string(something(instance.query_string, ""))
    nothing
end

"""
    get_promotion_query(query_string) -> Query

The search term's Query, normalised, made the first time (Wagtail's `Query.get`).
"""
get_promotion_query(query_string::AbstractString) = first(Juango.get_or_create(Query; query_string = normalise_query_string(query_string)))

"How often the search term was searched for: its daily hits added up (Wagtail's `Query.hits`)."
function query_hits(q::Query)
    s = Juango.aggregate(filter(objects(QueryDailyHits); query_id = q.id); total = Juango.Sum("hits"))[:total]
    s === nothing || s === missing ? 0 : Int(s)
end

"""
    add_query_hit!(q; date = today)

A search for the term on that day: its daily hits for the day go up by one (Wagtail's `Query.add_hit`).
"""
function add_query_hit!(q::Query; date = nothing)
    d = date === nothing ? Dates.Date(Juango.localtime(timezone_now())) : date
    dh = first(Juango.get_or_create(QueryDailyHits; query_id = q.id, date = d))
    update!(filter(objects(QueryDailyHits); id = dh.id); hits = F(:hits) + 1)
    nothing
end

"""
    most_popular_queries(; date_since = nothing) -> QuerySet

The search terms people searched for (since a date), the most searched for first, each with its hits as `_hits`
(Wagtail's `Query.get_most_popular`).
"""
function most_popular_queries(; date_since = nothing)
    hits = date_since === nothing ? Juango.Sum("daily_hits__hits") : Juango.Sum("daily_hits__hits"; filter = Q(daily_hits__date__gte = date_since))
    qs = filter(objects(Query); daily_hits__isnull = false)
    date_since === nothing || (qs = filter(qs; daily_hits__date__gte = date_since))
    ids = unique(collect(values_list(qs, :id; flat = true)))
    order_by(Juango.annotate(filter(objects(Query); id__in = ids); _hits = hits), "-_hits", "id")
end

"Delete the search terms with no daily hits and no promotions (Wagtail's `Query.garbage_collect`)."
function garbage_collect_queries!()
    used = union(Set(values_list(objects(QueryDailyHits), :query_id; flat = true)), Set(values_list(objects(SearchPromotion), :query_id; flat = true)))
    Juango.delete!(exclude(objects(Query); id__in = collect(used)))
    nothing
end
"Delete the daily hits older than `days` days (`WAGTAILSEARCH_HITS_MAX_AGE`, 7) (Wagtail's `QueryDailyHits.garbage_collect`)."
function garbage_collect_query_hits!(; days = nothing)
    days = days === nothing ? get(settings, :WAGTAILSEARCH_HITS_MAX_AGE, 7) : days
    min_date = Dates.Date(Juango.localtime(timezone_now())) - Dates.Day(days)
    Juango.delete!(filter(objects(QueryDailyHits); date__lt = min_date))
    nothing
end

"""
    get_search_promotions(search_query) -> QuerySet

The editor's picks for what was searched for, in order; none for no search (Wagtail's `get_search_promotions` tag).
"""
function get_search_promotions(search_query)
    (search_query === nothing || isempty(string(search_query))) && return Juango.none(objects(SearchPromotion))
    filter(objects(SearchPromotion); query_id = get_promotion_query(string(search_query)).id)
end

"The search promotions' permission policy (Wagtail registers SearchPromotion's): its model permissions."
search_promotion_permission_policy() = ModelPermissionPolicy(SearchPromotion)
