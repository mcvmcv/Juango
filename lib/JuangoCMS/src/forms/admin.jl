# The forms' admin (Wagtail's wagtail.contrib.forms views, panels, forms and wagtail_hooks): the "Forms" menu item, the
# index of the form pages a user may see the submissions of, each page's submissions (filtered by date, ordered,
# exported as CSV or XLSX, deleted), the submissions panel of the page editor, and the page form's check that no two form
# fields have the same name. Its URLs are the editor's (`cmsadmin:forms_*`).

# --- the page editor -------------------------------------------------------------------------------------------------

"""
    FormSubmissionsPanel(; heading = nothing, classname = "")

The editor's panel of a form page's submissions (Wagtail's FormSubmissionsPanel): how many there are (a link to their
listing) and when the latest came. It isn't shown for a page without submissions. `heading` defaults to
\"<page type> submissions\".
"""
struct FormSubmissionsPanel <: Panel
    heading::Union{Nothing,String}
    classname::String
end
FormSubmissionsPanel(; heading = nothing, classname = "") = FormSubmissionsPanel(heading === nothing ? nothing : string(heading), string(classname))

panel_submissions(@nospecialize(page)) =
    page isa AbstractForm && page.id !== nothing ? get_submissions(page) : nothing
"Whether the panel shows for this page (Wagtail's `is_shown`): it has submissions."
is_shown(p::FormSubmissionsPanel, @nospecialize(page)) = (qs = panel_submissions(page); qs !== nothing && exists(qs))
function render_panel(p::FormSubmissionsPanel, form; instance = nothing)
    is_shown(p, instance) || return ""
    qs = panel_submissions(instance)
    n = count(qs)
    last_time = last(order_by(qs, "submit_time")).submit_time
    heading = something(p.heading, fmt("%(model_name)s submissions", (; model_name = verbose_type_name(typeof(instance)))))
    url = admin_url("forms_list_submissions"; page_id = instance.id)
    "<div class=\"panel form-submissions-panel " * hesc(p.classname) * "\"><h3>" * hesc(heading) * "</h3>" *
    "<p><span class=\"w-label-3\">" * hesc(gettext("Total submissions")) * "</span> <a href=\"" * hesc(url) * "\">" *
    hesc(Juango.intcomma(n)) * "</a></p><p><span class=\"w-label-3\">" * hesc(gettext("Latest submission")) * "</span> " *
    hesc(Juango.display_string(last_time)) * "</p></div>"
end

# --- the page form: no two form fields with the same name (Wagtail's WagtailAdminFormPageForm.clean) ------------------

"The form field relations of a page type (its child relations to AbstractFormField models)."
form_field_relations(@nospecialize(T)) = [r for r in child_relations(T) if r.model <: AbstractFormField]

"""
    form_page_form_clean(T, form)

A form page's editor form check (Wagtail's WagtailAdminFormPageForm.clean): within each formset of form fields, the
fields (but those being deleted) must have different clean names (a saved field's own, else `get_field_clean_name`).
The default `page_form_clean` of form page types; call it from your own method.
"""
function form_page_form_clean(@nospecialize(T), form)
    form isa ClusterForm || return nothing
    for r in form_field_relations(T)
        cfs = get(form.formsets, string(r.name), nothing)
        cfs === nothing && continue
        fs = cfs.formset
        rows = ClusterForm[cf for cf in cfs.forms]
        for row in rows
            Juango.is_valid(row.form)
            # (the field as its row would make it: Django's form.instance after _post_clean)
            Juango.construct_instance(row.form, row.instance)
        end
        name_of(row) = (cn = something(row.instance.clean_name, ""); isempty(cn) ? get_field_clean_name(row.instance) : cn)
        live = [row for row in rows if !(fs.can_delete && Juango.marked_delete(fs, row.form))]
        seen, dups = Set{String}(), Set{String}()
        for row in live
            n = name_of(row)
            n in seen ? push!(dups, n) : push!(seen, n)
        end
        isempty(dups) && continue
        for row in live
            n = name_of(row)
            n in dups || continue
            msg = isempty(something(row.instance.clean_name, "")) ?
                fmt("Field name '%(duplicate_clean_name)s' conflicts with another field. Please change the label.", (; duplicate_clean_name = n)) :
                fmt("The name '%(duplicate_clean_name)s' is already assigned to this field and cannot be changed. Please enter a different label for the conflicting field.",
                    (; duplicate_clean_name = n))
            Juango.add_error!(row.form, :label, msg)
        end
    end
    nothing
end
page_form_clean(@nospecialize(T::Type{<:AbstractForm}), form) = form_page_form_clean(T, form)

# --- helpers -----------------------------------------------------------------------------------------------------------

forms_url(name; kw...) = admin_url("forms_" * name; kw...)
require_forms_app() = Juango.is_installed("cmsforms") || throw(Http404("The forms app isn't installed"))
form_breadcrumbs(label = nothing) = label === nothing ? Any[Dict("url" => "", "title" => gettext("Forms"))] :
    Any[Dict("url" => forms_url("index"), "title" => gettext("Forms")), Dict("url" => "", "title" => label)]
"The request's query string, without `drop` (Django's `request.GET.urlencode()`, less some keys)."
function query_without(req, drop...)
    q = Juango.QueryDict()
    for (k, vs) in req.GET.data
        k in drop && continue
        foreach(v -> Juango.appendlist!(q, k, v), vs)
    end
    Juango.urlencode(q)
end

"The menu item of the forms (Wagtail's FormsMenuItem): for those who may see the submissions of some form page."
function forms_menu_item(req)
    Juango.is_installed("cmsforms") || return nothing
    exists(get_forms_for_user(req.user)) || return nothing
    Dict{String,Any}("label" => gettext("Forms"), "url" => forms_url("index"), "name" => "forms", "icon" => "form", "order" => 700)
end

# --- the form pages (Wagtail's FormPagesListView) -------------------------------------------------------------------

const FORM_PAGE_ORDERINGS = ["title", "-title", "latest_revision_created_at", "-latest_revision_created_at", "content_type",
                             "-content_type", "live", "-live"]

function forms_index_view(req::Request; results_only::Bool = false)
    require_forms_app()
    user_has_any_page_permission(req.user, ["add", "change", "publish", "bulk_delete", "lock", "unlock"]) || throw(Juango.PermissionDenied())
    qs = get_forms_for_user(req.user)
    q = strip(get(req.GET, "q", ""))
    isempty(q) || (qs = filter(qs; title__icontains = q))
    types = sort!(get_form_types(); by = ct -> ct.model)
    chosen = Int[i for i in (tryparse(Int, v) for v in Juango.getlist(req.GET, "content_type")) if i !== nothing]
    isempty(chosen) || (qs = filter(qs; content_type_id__in = chosen))
    i18n_enabled() && (qs = locale_filtered(req, qs))      # (with WAGTAIL_I18N_ENABLED, ?locale=)
    ordering = get(req.GET, "ordering", "-latest_revision_created_at")
    ordering in FORM_PAGE_ORDERINGS || (ordering = "-latest_revision_created_at")
    qs = ordering in ("latest_revision_created_at", "-latest_revision_created_at") ?
        order_by(qs, startswith(ordering, "-") ? Juango.Desc(:latest_revision_created_at; nulls_last = true) :
                                                Juango.Asc(:latest_revision_created_at; nulls_first = true), "path") :
        order_by(qs, ordering, "path")
    paginator = Juango.Paginator(qs, 20)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    form_pages = Any[specific(p) for p in page_obj.object_list]
    rows = Any[Dict{String,Any}("page" => p, "title" => admin_display_title(p), "url" => forms_url("list_submissions"; page_id = p.id),
                                "edit_url" => admin_url("edit"; page_id = p.id), "type" => verbose_type_name(typeof(p)),
                                "content_type" => get_for_model(typeof(p)), "status" => status_string(p)) for p in form_pages]
    cts = Any[Dict{String,Any}("id" => ct.id, "label" => verbose_type_name(model_class(ct)), "checked" => ct.id in chosen) for ct in types]
    # (the locale filter's pill, as Wagtail's drilldown filters have: its remove link reloads the results without it)
    locale = strip(get(req.GET, "locale", ""))
    active = Any[]
    if i18n_enabled() && !isempty(locale)
        name = something(get(Dict(content_language_list()), locale, nothing), locale)
        rm = history_query_without(req, "locale", nothing)
        push!(active, Dict{String,Any}("id" => "id_locale", "label" => gettext("Locale"), "value" => name, "remove_url" => rm,
                                       "swap_url" => swap_results_url(rm, forms_url("index_results"))))
    end
    ctx = (; filters = Dict{String,Any}("active" => active), form_pages = form_pages, rows = rows, page_obj = page_obj, paginator = paginator, query_string = q, content_types = cts,
           ordering = ordering, results_url = forms_url("index_results"), locale = get(req.GET, "locale", ""),
           locale_choices = i18n_enabled() ? locale_filter_choices() : Any[], breadcrumbs = form_breadcrumbs(),
           prev_url = page_obj.has_previous ? images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? images_query_with(req, "p" => page_obj.number + 1) : nothing)
    render_admin(req, results_only ? "forms/index_results.html" : "forms/index.html", gettext("Forms"); ctx...)
end
forms_index_results_view(req::Request) = forms_index_view(req; results_only = true)

# --- a page's submissions (Wagtail's SubmissionsListView) -----------------------------------------------------------

"""
    SubmissionsListView(; paginate_by = 20, default_ordering = ["-submit_time"], ordering_csv = ["submit_time"],
                        orderable_fields = ["id", "submit_time"])

How a form page's submissions are listed (Wagtail's SubmissionsListView options): rows a page, the default order (the
export's), and the fields `?order_by=` may name. A page type's `get_submissions_list_view_class(page)` returns one.
"""
Base.@kwdef struct SubmissionsListView
    paginate_by::Int = 20
    default_ordering::Vector{String} = ["-submit_time"]
    ordering_csv::Vector{String} = ["submit_time"]
    orderable_fields::Vector{String} = ["id", "submit_time"]
end
"`get_submissions_list_view_class(page)`: its submissions listing's options, a `SubmissionsListView`."
get_submissions_list_view_class(@nospecialize(page::AbstractForm)) = SubmissionsListView()

"A form page by id (404 when there's none, or it isn't a form page)."
function admin_form_page(page_id)
    p = admin_page(page_id)
    p isa AbstractForm || throw(Http404("Not a form page"))
    p
end
require_form_access(req, page_id) =
    exists(filter(get_forms_for_user(req.user); id = page_id)) || throw(Juango.PermissionDenied())

"The ordering `?order_by=` asks for, of the orderable fields (else the default): field => (prefix, \"ascending\"/\"descending\")."
function validated_ordering(req, view::SubmissionsListView, for_export::Bool)
    strs = Juango.getlist(req.GET, "order_by")
    isempty(strs) && (strs = for_export ? view.ordering_csv : view.default_ordering)
    out = ODict{String,Tuple{String,String}}()
    for o in strs
        prefix, name = startswith(o, "-") ? ("-", o[2:end]) : ("", o)
        name in view.orderable_fields && (out[name] = (prefix, prefix == "-" ? "descending" : "ascending"))
    end
    out
end

"The date filter (Wagtail's SubmissionsListFilterSet): `date_from` and `date_to` (whole days)."
function submissions_date_form(req)
    Juango.Form([:date_from => Juango.DateField(required = false, label = gettext("Date from"),
                                                widget = Juango.DateInput(Dict("placeholder" => gettext("Date from")))),
                 :date_to => Juango.DateField(required = false, label = gettext("Date to"),
                                              widget = Juango.DateInput(Dict("placeholder" => gettext("Date to"))))];
                data = req.GET, name = "SubmissionsListFilterSet")
end
function filter_submissions(qs, form)
    Juango.is_valid(form) || return qs
    tz(dt) = get(settings, :USE_TZ, false) === true ? Juango.make_aware(dt) : dt
    f, t = get(form.cleaned_data, :date_from, nothing), get(form.cleaned_data, :date_to, nothing)
    f === nothing || (qs = filter(qs; submit_time__gte = tz(DateTime(f))))
    t === nothing || (qs = filter(qs; submit_time__lt = tz(DateTime(t) + Day(1))))
    qs
end

"A submission's value as a listing or an export shows it: a list joined with commas."
submission_cell(v::AbstractVector) = join(string.(v), ", ")
submission_cell(v) = v
"A value as the CSV has it (Python's `str`): times as \"2013-01-01 12:00:00+00:00\"."
function csv_text(v)
    v === nothing && return ""
    if v isa Juango.TimeZones.ZonedDateTime
        v = DateTime(Juango.TimeZones.astimezone(v, Juango.UTC_TZ))
        return csv_datetime(v) * "+00:00"
    end
    v isa DateTime && return csv_datetime(v) * (get(settings, :USE_TZ, false) === true ? "+00:00" : "")
    string(v)
end
csv_datetime(v::DateTime) = Dates.format(v, "yyyy-mm-dd HH:MM:SS") * (Dates.millisecond(v) == 0 ? "" : "." * lpad(Dates.millisecond(v) * 1000, 6, '0'))

"The spreadsheet of the submissions (Wagtail's SpreadsheetExportMixin): the data fields' labels, then a row each."
function submissions_export(page, qs, format)
    fields = get_data_fields(page)
    rows = Vector{Any}[Any[submission_cell(get(get_data(s), name, nothing)) for (name, _) in fields] for s in qs]
    headings = Any[label for (_, label) in fields]
    filename = string(page.slug, "-export-", Dates.format(today(), "yyyy-mm-dd"))
    format == "xlsx" && return Juango.XlsxResponse(vcat([headings], rows); filename = filename * ".xlsx")
    io = IOBuffer()
    for row in vcat([headings], rows)
        print(io, join((Juango.csv_field(csv_text(v)) for v in row), ","), "\r\n")
    end
    r = HttpResponse(take!(io); content_type = "text/csv; charset=utf-8")
    Juango.setheader!(r, "Content-Disposition", Juango.content_disposition(filename * ".csv"; attachment = true))
    r
end

function list_submissions_view(req::Request; page_id, results_only::Bool = false)
    require_forms_app()
    page = admin_form_page(page_id)
    require_form_access(req, page.id)
    view = get_submissions_list_view_class(page)
    export_format = get(req.GET, "export", "")
    is_export = req.method == "POST" && export_format in ("csv", "xlsx")
    if req.method == "POST" && !is_export
        qsr = query_without(req, "export")
        return redirect_to(forms_url("list_submissions"; page_id = page.id) * (isempty(qsr) ? "" : "?" * qsr))
    end
    date_form = submissions_date_form(req)
    qs = filter_submissions(get_submissions(page), date_form)
    ordering = validated_ordering(req, view, is_export)
    orders = String[p * n for (n, (p, _)) in ordering]
    qs = isempty(orders) ? qs : order_by(qs, orders...)
    is_export && return submissions_export(page, qs, export_format)
    paginator = Juango.Paginator(qs, view.paginate_by)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    submissions = collect(page_obj.object_list)
    fields = get_data_fields(page)
    data_rows = Any[]
    for s in submissions
        d = get_data(s)
        push!(data_rows, Dict{String,Any}("model_id" => s.id, "fields" => Any[submission_cell(get(d, name, nothing)) for (name, _) in fields]))
    end
    data_headings = Any[]
    for (name, label) in fields
        order = nothing
        if name in view.orderable_fields
            o = get(ordering, name, nothing)
            order = o === nothing ? "orderable" : o[2]
        end
        push!(data_headings, Dict{String,Any}("name" => name, "label" => label, "order" => order))
    end
    index = forms_url("list_submissions"; page_id = page.id)
    qsr = Juango.urlencode(req.GET)
    exq(f) = (q = query_without(req, "export"); index * "?" * (isempty(q) ? "" : q * "&") * "export=" * f)
    ctx = (; form_page = page, submissions = submissions, data_headings = data_headings, data_rows = data_rows, page_obj = page_obj,
           paginator = paginator, date_form = date_form, next_url = index * "?" * qsr,
           delete_url = forms_url("delete_submissions"; page_id = page.id), results_url = forms_url("list_submissions_results"; page_id = page.id),
           csv_url = exq("csv"), xlsx_url = exq("xlsx"), subtitle = admin_display_title(page),
           prev_url = page_obj.has_previous ? images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? images_query_with(req, "p" => page_obj.number + 1) : nothing,
           breadcrumbs = form_breadcrumbs(gettext("Form data")))
    title = fmt("Submissions of %(form_title)s", (; form_title = uppercasefirst(admin_display_title(page))))
    render_admin(req, results_only ? "forms/list_submissions.html" : "forms/submissions_index.html", title; ctx...)
end
list_submissions_results_view(req::Request; page_id) = list_submissions_view(req; page_id = page_id, results_only = true)

# --- deleting submissions (Wagtail's DeleteSubmissionsView) ---------------------------------------------------------

function delete_submissions_view(req::Request; page_id)
    require_forms_app()
    require_form_access(req, page_id)
    page = admin_form_page(page_id)
    ids = Int[i for i in (tryparse(Int, v) for v in Juango.getlist(req.GET, "selected-submissions")) if i !== nothing]
    submissions = filter(get_submissions(page); id__in = ids)
    success = something(next_url(req), forms_url("list_submissions"; page_id = page.id))
    if req.method == "POST"
        n = count(submissions)
        delete!(submissions)
        Juango.Messages.success!(req, Juango.interpolate(Juango.ngettext("One submission has been deleted.",
                                                                         "%(count)d submissions have been deleted.", n),
                                                         Dict{String,Any}("count" => n)); fail_silently = true)
        return redirect_to(success)
    end
    render_admin(req, "forms/confirm_delete.html", fmt("Delete form data %(title)s", (; title = admin_display_title(page)));
                 page = page, submissions = collect(submissions), count = count(submissions), next_url = success,
                 query = Juango.urlencode(req.GET), breadcrumbs = form_breadcrumbs(gettext("Delete form data")))
end

# --- the URLs -----------------------------------------------------------------------------------------------------

function cms_forms_admin_urls(v)
    Any[
        Juango.path("forms/", v(forms_index_view); name = "forms_index"),
        Juango.path("forms/results/", v(forms_index_results_view); name = "forms_index_results"),
        Juango.path("forms/submissions/<int:page_id>/", v(list_submissions_view); name = "forms_list_submissions"),
        Juango.path("forms/submissions/<int:page_id>/results/", v(list_submissions_results_view); name = "forms_list_submissions_results"),
        Juango.path("forms/submissions/<int:page_id>/delete/", v(delete_submissions_view); name = "forms_delete_submissions"),
    ]
end
