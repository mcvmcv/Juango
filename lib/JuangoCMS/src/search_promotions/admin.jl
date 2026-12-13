# The search promotions' admin (Wagtail's wagtail.contrib.search_promotions views, forms and wagtail_hooks): the
# promoted results by search term (searched, ordered by term or views), adding and editing a term's recommendations
# (a page or an external link each, in order), deleting them all, the popular search terms chooser, and the "Search
# terms" report. Its URLs are the editor's (`cmsadmin:searchpromotions_*`, under searchpicks/); a user needs the search
# promotions' model permissions (`search_promotion_permission_policy()`), the report a superuser.

# --- the forms (Wagtail's QueryForm, SearchPromotionForm and SearchPromotionsFormSet) -------------------------------------

"The search term's form (Wagtail's QueryForm): the term, required (an existing one is fine: no uniqueness check)."
query_form(; data = nothing, initial = Dict{Symbol,Any}()) =
    Juango.Form([:query_string => Juango.CharField(label = gettext("Search term(s)/phrase"), required = true,
                                                   help_text = gettext("Enter the full search string to match. An exact match is required for your Promoted Results to be displayed, wildcards are NOT allowed."))];
                data = data, initial = initial, name = "QueryForm")

"Whether a raw value is empty (the page chooser's empty value is no page, as Wagtail's AdminPageChooser)."
promotion_raw_blank(v) = v === nothing || (v isa AbstractVector && (isempty(v) || promotion_raw_blank(first(v)))) || (v isa AbstractString && isempty(strip(v)))
function promotion_raw(form, name::Symbol)
    i = findfirst(f -> f.name === name, form.fields)
    i === nothing ? nothing : Juango.raw_value(form, form.fields[i])
end

"""
A recommendation's checks (Wagtail's SearchPromotionForm.clean): a page or an external link but not both, and the
link's text with its URL. (The values as given, so an invalid URL isn't counted as none.)
"""
function search_promotion_form_clean(form)
    page, url, text = promotion_raw(form, :page), promotion_raw(form, :external_link_url), promotion_raw(form, :external_link_text)
    if promotion_raw_blank(page)
        if !promotion_raw_blank(url)
            promotion_raw_blank(text) &&
                Juango.add_error!(form, :external_link_text, gettext("You must enter an external link text if you enter an external link URL."))
        else
            Juango.add_error!(form, nothing, gettext("You must recommend a page OR an external link."))
        end
    elseif !promotion_raw_blank(url)
        Juango.add_error!(form, nothing, gettext("Please only select a page OR enter an external link."))
    end
    nothing
end

search_promotion_row_form(; data = nothing, instance = nothing, prefix = nothing, initial = Dict{Symbol,Any}()) =
    Juango.ModelForm(SearchPromotion; data = data, instance = instance, prefix = prefix, initial = initial,
                     fields = [:page, :external_link_url, :external_link_text, :description],
                     widgets = Dict{Symbol,Any}(:page => RedirectPageChooser(), :description => Juango.Textarea(Dict("rows" => "3"))),
                     clean = search_promotion_form_clean)

"The formset's check (Wagtail's SearchPromotionsFormSet.clean): at least one recommendation, not deleted, not left blank."
function search_promotions_formset_clean(fs)
    forms = fs.forms
    non_deleted = length(forms)
    non_empty = 0
    for f in forms
        Juango.marked_delete(fs, f) && (non_deleted -= 1)
        (f.instance === nothing || f.instance.id === nothing) && !Juango.has_changed(f) || (non_empty += 1)
    end
    (non_deleted < 1 || non_empty < 1) && Juango.add_error!(fs, gettext("Please specify at least one recommendation for this search term."))
    nothing
end

const SEARCH_PROMOTIONS_FORMSET = Ref{Any}(nothing)
"The search term's recommendations (Wagtail's SearchPromotionsFormSet: ordered, deletable, no extra forms), prefix \"editors_picks\"."
function search_promotions_formset(; data = nothing, instance = nothing)
    if SEARCH_PROMOTIONS_FORMSET[] === nothing
        SEARCH_PROMOTIONS_FORMSET[] = Juango.inlineformset_factory(Query, SearchPromotion; fk = :query, form = search_promotion_row_form,
                                                                   can_order = true, can_delete = true, extra = 0,
                                                                   clean = search_promotions_formset_clean)
    end
    SEARCH_PROMOTIONS_FORMSET[](data; instance = instance, prefix = "editors_picks")
end

"A recommendation's form as the editor shows it: its fields, its id, order and delete flag hidden."
function search_promotion_row(form, i)
    p = form.prefix
    inst = form.instance
    order = something(get(form.cleaned_data, :ORDER, nothing), promotion_raw(form, :ORDER), i - 1)
    order isa AbstractVector && (order = isempty(order) ? i - 1 : first(order))
    deleted = !promotion_raw_blank(promotion_raw(form, :DELETE)) && string(something(promotion_raw(form, :DELETE), "")) != "false"
    Dict{String,Any}("prefix" => p, "id" => inst === nothing || inst.id === nothing ? "" : string(inst.id), "order" => string(order),
                     "deleted" => deleted, "errors" => Juango.non_field_errors(form),
                     "fields_html" => SafeString(join(image_field_html(form, n) for n in (:page, :external_link_url, :external_link_text, :description))))
end

# --- helpers ------------------------------------------------------------------------------------------------------------

searchpromotions_url(name; kw...) = admin_url("searchpromotions_" * name; kw...)
function require_search_promotions_app()
    Juango.is_installed("cmssearchpromotions") || throw(Http404("The search promotions app isn't installed"))
end
require_search_promotion_permission(req, actions...) =
    user_has_any_permission(search_promotion_permission_policy(), req.user, collect(actions)) || throw(Juango.PermissionDenied())
function admin_promotion_query(id)
    i = id isa Integer ? id : tryparse(Int, string(id))
    q = i === nothing ? nothing : first(filter(objects(Query); id = i))
    q === nothing && throw(Http404("No query with id $id"))
    q
end
searchpromotions_breadcrumbs(label = nothing) = label === nothing ? Any[Dict("url" => "", "title" => gettext("Promoted search results"))] :
    Any[Dict("url" => searchpromotions_url("index"), "title" => gettext("Promoted search results")), Dict("url" => "", "title" => label)]

"The Settings menu's item (Wagtail's SearchPicksMenuItem, order 900): for those who may add, change or delete promotions."
function search_promotions_menu_item(req)
    Juango.is_installed("cmssearchpromotions") || return nothing
    user_has_any_permission(search_promotion_permission_policy(), req.user, ["add", "change", "delete"]) || return nothing
    MenuItem(gettext("Promoted search results"), searchpromotions_url("index"); name = "promoted-search-results", icon_name = "pick", order = 900)
end
"The Reports menu's \"Search terms\" item (Wagtail's, an AdminOnlyMenuItem, order 1300)."
function search_terms_report_menu_items(req)
    (Juango.is_installed("cmssearchpromotions") && is_superuser(req.user)) || return Any[]
    Any[Dict{String,Any}("label" => gettext("Search terms"), "url" => searchpromotions_url("search_terms"), "name" => "search-terms",
                         "icon" => "search", "classname" => "", "order" => 1300)]
end

# --- the listing (Wagtail's IndexView) ------------------------------------------------------------------------------

const SEARCH_PROMOTION_ORDERINGS = ["query_string", "-query_string", "views", "-views"]

"The search terms with promotions, searched, each with its views (`views`, the daily hits added up), ordered."
function search_promotions_queryset(req)
    has = unique(collect(values_list(objects(SearchPromotion), :query_id; flat = true)))
    qs = Juango.annotate(filter(objects(Query); id__in = has); views = Juango.Coalesce(Juango.Sum("daily_hits__hits"), Value(0)))
    q = strip(get(req.GET, "q", ""))
    isempty(q) || (qs = filter(qs; query_string__icontains = q))
    ordering = get(req.GET, "ordering", "query_string")
    ordering in SEARCH_PROMOTION_ORDERINGS || (ordering = "query_string")
    order_by(qs, ordering, "id"), ordering, q
end

function searchpromotions_index_view(req::Request; results_only::Bool = false)
    require_search_promotions_app()
    require_search_promotion_permission(req, "add", "change", "delete")
    qs, ordering, q = search_promotions_queryset(req)
    paginator = Juango.Paginator(qs, 20)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    queries = collect(page_obj.object_list)
    # (the recommendations of the page's terms in one query, their pages in another: no N+1)
    picks = isempty(queries) ? Any[] : collect(select_related(filter(objects(SearchPromotion); query_id__in = Any[x.id for x in queries]), :page))
    by_query = Dict{Any,Vector{Any}}()
    for p in picks
        push!(get!(by_query, p.query_id, Any[]), p)
    end
    index = searchpromotions_url("index")
    columns = Any[Dict("label" => gettext(l), "url" => k === nothing ? nothing : index * images_query_with(req, "ordering" => (ordering == k ? "-" * k : k), "p" => nothing),
                       "sorted" => k === nothing ? nothing : ordering == k ? "asc" : ordering == "-" * k ? "desc" : nothing)
               for (l, k) in ("Search term(s)" => "query_string", "Promoted results" => nothing, "Views" => "views")]
    rows = Any[]
    for x in queries
        ps = Any[Dict{String,Any}("title" => search_promotion_title(p), "page_id" => p.page_id,
                                  "edit_url" => p.page_id === nothing ? nothing : admin_url("edit"; page_id = p.page_id),
                                  "external_link_url" => p.external_link_url) for p in get(by_query, x.id, Any[])]
        push!(rows, Dict{String,Any}("query" => x, "query_string" => x.query_string, "edit_url" => searchpromotions_url("edit"; query_id = x.id),
                                     "picks" => ps, "views" => something(x.views, 0)))
    end
    can_add = user_has_permission(search_promotion_permission_policy(), req.user, "add")
    ctx = (; queries = queries, object_list = qs, rows = rows, page_obj = page_obj, paginator = paginator, query_string = q, ordering = ordering,
           columns = columns, is_searching = !isempty(q), results_url = searchpromotions_url("index_results"),
           add_url = can_add ? searchpromotions_url("add") : nothing,
           prev_url = page_obj.has_previous ? images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? images_query_with(req, "p" => page_obj.number + 1) : nothing,
           breadcrumbs = searchpromotions_breadcrumbs())
    results_only ? render_admin(req, "search_promotions/index_results.html", gettext("Promoted search results"); ctx...) :
                   render_admin(req, "search_promotions/index.html", gettext("Promoted search results"); ctx...)
end
searchpromotions_index_results_view(req::Request) = searchpromotions_index_view(req; results_only = true)

# --- adding and editing (Wagtail's SearchPromotionCreateEditMixin) -------------------------------------------------------

"""
Save the recommendations (Wagtail's `save_searchpicks`): the deleted ones logged and deleted, the others saved in their
order (`sort_order`) under `query` and logged (created; edited when changed, or all of them when the term changed), then
all of the old term's moved to the new term.
"""
function save_search_promotions!(fs, query::Query, new_query::Query, user)
    atomic() do
        for f in Juango.deleted_forms(fs)
            inst = f.instance
            (inst === nothing || inst.id === nothing) && continue
            log_action(inst, "wagtail.delete"; user = user, deleted = true)
            Juango.delete!(inst)
        end
        for (i, f) in enumerate(Juango.ordered_forms(fs))
            isnew = f.instance === nothing || f.instance.id === nothing
            changed = Juango.has_changed(f)
            obj = save!(f; commit = false)
            obj.query_id = query.id
            obj.sort_order = i - 1
            save!(obj)
            if isnew
                log_action(obj, "wagtail.create"; user = user, content_changed = true)
            elseif changed || query.id != new_query.id
                log_action(obj, "wagtail.edit"; user = user, content_changed = changed)
            end
        end
        query.id == new_query.id || update!(filter(objects(SearchPromotion); query_id = query.id); query_id = new_query.id)
    end
    nothing
end

"The add and edit views' page: the term's form, the recommendations' formset, their markup."
function search_promotions_form_page(req, template, title, form, fs; kw...)
    render_admin(req, template, title; form = form, searchpicks_formset = fs, form_html = SafeString(image_form_html(form)),
                 picks = Any[search_promotion_row(f, i) for (i, f) in enumerate(fs.forms)],
                 empty_pick = search_promotion_row(Juango.empty_form(fs), 0), formset_prefix = "editors_picks",
                 chooser_url = searchpromotions_url("chooser"), kw...)
end

"""
The add and edit views' POST (Wagtail's `is_valid` and `form_valid`): the term's form valid, the term's Query (made the
first time) and the recommendations valid, they're saved and it's back to the listing; else the page again, its errors
shown. Adding to an existing term adds to its recommendations.
"""
function search_promotions_post(req, query, template, title, success, error_msg; kw...)
    form = query_form(; data = req.POST)
    if !Juango.is_valid(form)
        fs = search_promotions_formset(; data = req.POST, instance = query)
        Juango.is_valid(fs)                     # (its errors shown too)
        Juango.Messages.error!(req, error_msg; fail_silently = true)
        return search_promotions_form_page(req, template, title, form, fs; kw...)
    end
    new_query = get_promotion_query(form.cleaned_data[:query_string])
    query === nothing && (query = new_query)
    fs = search_promotions_formset(; data = req.POST, instance = query)
    if !Juango.is_valid(fs)
        errs = Juango.non_form_errors(fs)
        Juango.Messages.error!(req, isempty(errs) ? error_msg : join(errs, " "); fail_silently = true)
        return search_promotions_form_page(req, template, title, form, fs; kw...)
    end
    save_search_promotions!(fs, query, new_query, req.user)
    Juango.Messages.success!(req, fmt(success, (; query = new_query.query_string)); fail_silently = true)
    redirect_to(searchpromotions_url("index"))
end

function searchpromotions_add_view(req::Request)
    require_search_promotions_app()
    require_search_promotion_permission(req, "add")
    title = fmt("New: %(model_name)s", (; model_name = gettext("Promoted search result")))
    crumbs = searchpromotions_breadcrumbs(title)
    req.method == "POST" &&
        return search_promotions_post(req, nothing, "search_promotions/add.html", title, gettext("Editor's picks for '%(query)s' created."),
                                      gettext("Recommendations have not been created due to errors."); breadcrumbs = crumbs)
    search_promotions_form_page(req, "search_promotions/add.html", title, query_form(), search_promotions_formset(); breadcrumbs = crumbs)
end

function searchpromotions_edit_view(req::Request; query_id)
    require_search_promotions_app()
    q = admin_promotion_query(query_id)
    require_search_promotion_permission(req, "change")
    crumbs = searchpromotions_breadcrumbs(q.query_string)
    can_delete = user_has_permission(search_promotion_permission_policy(), req.user, "delete")
    extra = (; query = q, breadcrumbs = crumbs, delete_url = can_delete ? searchpromotions_url("delete"; query_id = q.id) : nothing)
    req.method == "POST" &&
        return search_promotions_post(req, q, "search_promotions/edit.html", q.query_string, gettext("Editor's picks for '%(query)s' updated."),
                                      gettext("Recommendations have not been saved due to errors."); extra...)
    search_promotions_form_page(req, "search_promotions/edit.html", q.query_string, query_form(; initial = Dict{Symbol,Any}(:query_string => q.query_string)),
                                search_promotions_formset(; instance = q); extra...)
end

function searchpromotions_delete_view(req::Request; query_id)
    require_search_promotions_app()
    q = admin_promotion_query(query_id)
    require_search_promotion_permission(req, "delete")
    if req.method == "POST"
        atomic() do                    # (each logged before it goes, as Wagtail's delete_action)
            for p in filter(objects(SearchPromotion); query_id = q.id)
                log_action(p, "wagtail.delete"; user = req.user, deleted = true)
            end
            Juango.delete!(filter(objects(SearchPromotion); query_id = q.id))
        end
        Juango.Messages.success!(req, gettext("Editor's picks deleted."); fail_silently = true)
        return redirect_to(searchpromotions_url("index"))
    end
    render_admin(req, "search_promotions/confirm_delete.html", fmt("Delete %(query)s", (; query = q.query_string)); query = q,
                 breadcrumbs = searchpromotions_breadcrumbs(q.query_string))
end

# --- the popular search terms chooser (Wagtail's queries chooser) -------------------------------------------------------

"""
`searchpicks/queries/chooser/`: the most popular search terms (`?q=` narrows them), 10 a page; a page out of range is a
404. A modal's JSON (`{"step": "chooser", "html": ...}`), or its results alone (`chooser/results/`).
"""
function searchpromotions_chooser_view(req::Request; results_only::Bool = false)
    require_search_promotions_app()
    queries = most_popular_queries()
    q = strip(get(req.GET, "q", ""))
    haskey(req.GET, "q") && !isempty(q) && (queries = filter(queries; query_string__icontains = normalise_query_string(q)))
    paginator = Juango.Paginator(queries, 10)
    n = tryparse(Int, get(req.GET, "p", "1"))
    (n === nothing || n < 1 || n > max(paginator.num_pages, 1)) && throw(Http404("Invalid page"))
    page_obj = Juango.get_page(paginator, n)
    rows = Any[Dict{String,Any}("id" => x.id, "query_string" => x.query_string, "hits" => something(x._hits, 0)) for x in page_obj.object_list]
    ctx = Dict{String,Any}("queries" => rows, "page_obj" => page_obj, "query_string" => q,
                           "results_url" => searchpromotions_url("chooserresults"))
    results_only && return render(req, ADMIN_TEMPLATES * "search_promotions/queries/chooser/results.html", admin_context(req, ""; (Symbol(k) => v for (k, v) in ctx)...))
    modal_response(req, "search_promotions/queries/chooser/chooser.html", ctx; json_data = Dict{String,Any}("step" => "chooser"))
end
searchpromotions_chooserresults_view(req::Request) = searchpromotions_chooser_view(req; results_only = true)

# --- the "Search terms" report (Wagtail's SearchTermsReportView) ---------------------------------------------------------

const SEARCH_TERMS_ORDERINGS = ["query_string", "-query_string", "_hits", "-_hits"]

"""
`searchpicks/reports/search-terms/`: the search terms people used, with their views (the most first), searched (`q`),
filtered by the date of their hits (`hit_date_from`, `hit_date_to`), ordered, exported as CSV or XLSX (POST with
`export=`). Superusers only.
"""
function search_terms_report_view(req::Request; results_only::Bool = false)
    require_search_promotions_app()
    is_superuser(req.user) || throw(Juango.PermissionDenied())
    g = req.GET
    qs = most_popular_queries()
    q = strip(get(g, "q", ""))
    isempty(q) || (qs = filter(qs; query_string__icontains = q))
    results_url = searchpromotions_url("search_terms_results")
    pills = Any[]
    from, to = wf_report_date(g, "hit_date_from"), wf_report_date(g, "hit_date_to")
    if from !== nothing || to !== nothing
        hq = Q()
        from === nothing || (hq = hq & Q(date__gte = from))
        to === nothing || (hq = hq & Q(date__lte = to))
        qs = filter(qs; id__in = unique(collect(values_list(filter(objects(QueryDailyHits), hq), :query_id; flat = true))))
        for (k, d) in (("hit_date_from", from), ("hit_date_to", to))
            d === nothing && continue
            remove = req.path * images_query_with(req, k => nothing, "p" => nothing)
            push!(pills, Dict{String,Any}("id" => "id_hit_date", "label" => gettext("Date"), "value" => string(d), "param" => k,
                                          "remove_url" => remove, "swap_url" => swap_results_url(remove, results_url)))
        end
    end
    ordering = get(g, "ordering", "-_hits")
    ordering in SEARCH_TERMS_ORDERINGS || (ordering = "-_hits")
    qs = order_by(qs, ordering, "id")
    format = get(g, "export", "")
    if req.method == "POST" && format in ("csv", "xlsx")
        return wf_report_export(Any[gettext("Search term(s)"), gettext("Views")], Any[Any[x.query_string, Int(something(x._hits, 0))] for x in qs],
                                format, "search-terms")
    end
    paginator = Juango.Paginator(qs, 50)
    page_obj = Juango.get_page(paginator, get(g, "p", "1"))
    index = searchpromotions_url("search_terms")
    columns = Any[Dict("label" => gettext(l), "url" => index * images_query_with(req, "ordering" => (ordering == k ? "-" * k : k), "p" => nothing),
                       "sorted" => ordering == k ? "asc" : ordering == "-" * k ? "desc" : nothing)
                  for (l, k) in ("Search term(s)" => "query_string", "Views" => "_hits")]
    rows = Any[Dict{String,Any}("query_string" => x.query_string, "hits" => Int(something(x._hits, 0))) for x in page_obj.object_list]
    filters = Dict{String,Any}("active" => pills, "results_url" => results_url,
                               "hit_date_from" => from === nothing ? "" : string(from), "hit_date_to" => to === nothing ? "" : string(to))
    title = gettext("Search terms")
    render_admin(req, results_only ? "search_promotions/search_terms_results.html" : "search_promotions/search_terms.html", title;
                 rows = rows, columns = columns, page_obj = page_obj, paginator = paginator, query_string = q, ordering = ordering,
                 filters = filters, breadcrumbs = Any[Dict{String,Any}("url" => "", "title" => title)],
                 export_url = req.path * images_query_with(req, "export" => nothing, "p" => nothing))
end
search_terms_report_results_view(req::Request) = search_terms_report_view(req; results_only = true)

# --- the URLs -------------------------------------------------------------------------------------------------------

cms_search_promotions_admin_urls(v) = Any[
    Juango.path("searchpicks/", v(searchpromotions_index_view); name = "searchpromotions_index"),
    Juango.path("searchpicks/results/", v(searchpromotions_index_results_view); name = "searchpromotions_index_results"),
    Juango.path("searchpicks/add/", v(searchpromotions_add_view); name = "searchpromotions_add"),
    Juango.path("searchpicks/<int:query_id>/", v(searchpromotions_edit_view); name = "searchpromotions_edit"),
    Juango.path("searchpicks/<int:query_id>/delete/", v(searchpromotions_delete_view); name = "searchpromotions_delete"),
    Juango.path("searchpicks/queries/chooser/", v(searchpromotions_chooser_view); name = "searchpromotions_chooser"),
    Juango.path("searchpicks/queries/chooser/results/", v(searchpromotions_chooserresults_view); name = "searchpromotions_chooserresults"),
    Juango.path("searchpicks/reports/search-terms/", v(search_terms_report_view); name = "searchpromotions_search_terms"),
    Juango.path("searchpicks/reports/search-terms/results/", v(search_terms_report_results_view); name = "searchpromotions_search_terms_results"),
]
