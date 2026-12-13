# The redirects' admin (Wagtail's wagtail.contrib.redirects views, forms and wagtail_hooks): a listing searched,
# filtered and ordered (and exported as CSV or XLSX), adding, editing and deleting redirects, and importing them from
# a file in two steps (choose the file, then its columns). Its URLs are the editor's (`cmsadmin:redirects_*`); a user
# needs the redirects' model permissions (`redirect_permission_policy()`).

# --- the forms ---------------------------------------------------------------------------------------------------------

"The redirect form's page chooser (Wagtail's AdminPageChooser): the page's id in a hidden input, and a button."
struct RedirectPageChooser <: Juango.AbstractWidget
    base::Juango.AbstractWidget
end
RedirectPageChooser() = RedirectPageChooser(Juango.TextInput())
function Juango.render(w::RedirectPageChooser, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing)
    id = value isa Model ? value.id : value === nothing || value == "" ? nothing : tryparse(Int, string(value))
    page = id === nothing ? nothing : first(filter(objects(Page); id = id))
    SafeString(chooser_html("page", name, page === nothing ? nothing : specific(page), gettext("Choose a page")))
end

"The redirect form's checks (Wagtail's RedirectForm.clean): a path without a site must not be another such redirect's."
function redirect_form_clean(form)
    cd = form.cleaned_data
    get(cd, :site, nothing) === nothing || return nothing
    old_path = get(cd, :old_path, nothing)
    old_path === nothing && return nothing         # (already an error)
    dups = filter(objects(Redirect); old_path = normalise_path(old_path), site__isnull = true)
    form.instance === nothing || form.instance.id === nothing || (dups = exclude(dups; id = form.instance.id))
    exists(dups) && Juango.add_error!(form, nothing, gettext("A redirect with this path already exists."))
    nothing
end

"""
    redirect_form(; data = nothing, instance = nothing) -> Form

The admin's form for a redirect (Wagtail's RedirectForm): its path, site (or all sites), whether it's permanent, and
its page or link.
"""
function redirect_form(; data = nothing, instance = nothing)
    site = Juango.ModelChoiceField(objects(Site); required = false, empty_label = gettext("All sites"), label = gettext("From site"))
    Juango.ModelForm(Redirect; data = data, instance = something(instance, Redirect()),
                     fields = [:old_path, :site, :is_permanent, :redirect_page, :redirect_link],
                     extra_fields = Pair{Symbol,Any}[:site => site], widgets = Dict{Symbol,Any}(:redirect_page => RedirectPageChooser()),
                     clean = redirect_form_clean, required_css_class = "required")
end

"The import's first step (Wagtail's ImportForm): the file, its `accept` the extensions given."
function redirect_import_form(extensions; data = nothing, files = nothing)
    accept = join(("." * e for e in extensions), ",")
    help = fmt("Supported formats: %(supported_formats)s.", (; supported_formats = join(uppercase.(extensions), ", ")))
    Juango.Form([:import_file => Juango.FileField(label = gettext("File to import"), help_text = help,
                                                  widget = Juango.FileInput(Dict("accept" => accept)))];
                data = data, files = files, name = "ImportForm")
end

const IMPORT_SIGNED_FIELDS = (:import_file_name, :input_format)
import_signer() = Juango.Signer(; salt = "juangocms.redirects.import")

"Sign the import's hidden values, so they come back as they were given (Wagtail's ConfirmImportManagementForm)."
sign_import_initial(initial) =
    Dict{Symbol,Any}(Symbol(k) => (Symbol(k) in IMPORT_SIGNED_FIELDS ? sign(import_signer(), string(v)) : v) for (k, v) in pairs(initial))

function unsign_import_fields(form)
    for k in IMPORT_SIGNED_FIELDS
        haskey(form.cleaned_data, k) || continue          # (missing: the field's own error)
        try
            form.cleaned_data[k] = Juango.unsign(import_signer(), string(form.cleaned_data[k]))
        catch e
            e isa Juango.BadSignature || rethrow()
            Juango.add_error!(form, nothing, sprint(showerror, e))
        end
    end
    nothing
end

import_hidden_fields() = Pair{Symbol,Any}[k => Juango.CharField(max_length = nothing, widget = Juango.HiddenInput()) for k in IMPORT_SIGNED_FIELDS]

"The file name and format the second step gets back, signed (Wagtail's ConfirmImportManagementForm)."
confirm_import_management_form(; data = nothing, initial = Dict{Symbol,Any}()) =
    Juango.Form(import_hidden_fields(); data = data, initial = sign_import_initial(initial), clean = unsign_import_fields,
                name = "ConfirmImportManagementForm")

"""
The import's second step (Wagtail's ConfirmImportForm): which columns are the old path and the target, the site, and
whether the redirects are permanent, with the signed file name and format. With more than one column the choices start
with an empty one.
"""
function confirm_import_form(headers; data = nothing, initial = Dict{Symbol,Any}())
    choices = Any[string(i - 1) => string(something(h, "")) for (i, h) in enumerate(headers)]
    length(headers) > 1 && pushfirst!(choices, "" => "---")
    fields = vcat(import_hidden_fields(), Pair{Symbol,Any}[
        :from_index => Juango.ChoiceField(choices; label = gettext("From field")),
        :to_index => Juango.ChoiceField(choices; label = gettext("To field")),
        :site => Juango.ModelChoiceField(objects(Site); required = false, empty_label = gettext("All sites"), label = gettext("From site")),
        :permanent => Juango.BooleanField(required = false, label = gettext("Permanent"))])
    init = sign_import_initial(initial)
    haskey(init, :permanent) || (init[:permanent] = true)
    Juango.Form(fields; data = data, initial = init, clean = unsign_import_fields, name = "ConfirmImportForm")
end

# --- helpers ------------------------------------------------------------------------------------------------------------

redirects_url(name; kw...) = admin_url("redirects_" * name; kw...)
redirects_policy() = redirect_permission_policy()
function require_redirects_app()
    Juango.is_installed("cmsredirects") || throw(Http404("The redirects app isn't installed"))
end
require_redirect_permission(req, actions...) =
    user_has_any_permission(redirects_policy(), req.user, collect(actions)) || throw(Juango.PermissionDenied())
function admin_redirect(id)
    i = id isa Integer ? id : tryparse(Int, string(id))
    r = i === nothing ? nothing : first(filter(objects(Redirect); id = i))
    r === nothing && throw(Http404("No redirect with id $id"))
    r
end
redirect_breadcrumbs(label = nothing) = label === nothing ? Any[Dict("url" => "", "title" => gettext("Redirects"))] :
    Any[Dict("url" => redirects_url("index"), "title" => gettext("Redirects")), Dict("url" => "", "title" => label)]

"The menu item of the redirects (Wagtail's RedirectsMenuItem): for those who may add, change or delete them."
function redirects_menu_item(req)
    Juango.is_installed("cmsredirects") || return nothing
    user_has_any_permission(redirects_policy(), req.user, ["add", "change", "delete"]) || return nothing
    Dict{String,Any}("label" => gettext("Redirects"), "url" => redirects_url("index"), "name" => "redirects")
end

# --- the listing (Wagtail's IndexView) ------------------------------------------------------------------------------

const REDIRECT_ORDERINGS = ["old_path", "-old_path", "site__site_name", "-site__site_name", "is_permanent", "-is_permanent"]
"The listing's sortable columns: label and ordering."
const REDIRECT_SORT_COLUMNS = ["From" => "old_path", "Site" => "site__site_name", "Type" => "is_permanent"]

"The redirects the listing shows: searched, filtered by type and site, ordered."
function redirects_queryset(req)
    qs = select_related(objects(Redirect), :redirect_page, :site)
    q = strip(get(req.GET, "q", ""))
    isempty(q) || (qs = filter(qs, Q(old_path__icontains = q) | Q(redirect_page__url_path__icontains = q) | Q(redirect_link__icontains = q)))
    t = get(req.GET, "is_permanent", "")
    t in ("True", "true", "1") && (qs = filter(qs; is_permanent = true))
    t in ("False", "false", "0") && (qs = filter(qs; is_permanent = false))
    sid = tryparse(Int, get(req.GET, "site", ""))
    sid === nothing || (qs = filter(qs; site = sid))
    ordering = get(req.GET, "ordering", "old_path")
    ordering in REDIRECT_ORDERINGS || (ordering = "old_path")
    order_by(qs, ordering), ordering, q
end

"The CSV or XLSX of the redirects (Wagtail's `list_export`): From, To, Type and Site."
function redirects_export(qs, format)
    site_text(s) = s === nothing ? nothing : string(s)
    rows = Vector{Any}[Any[r.old_path, redirect_link_url(r), is_permanent_display(r), site_text(r.site)] for r in qs]
    headings = Any[gettext("From"), gettext("To"), gettext("Type"), gettext("Site")]
    if format == "xlsx"
        return Juango.XlsxResponse(vcat([headings], rows); filename = "redirects.xlsx")
    end
    io = IOBuffer()
    for row in vcat([headings], rows)
        print(io, join((Juango.csv_field(v) for v in row), ","), "\r\n")
    end
    r = HttpResponse(take!(io); content_type = "text/csv; charset=utf-8")
    Juango.setheader!(r, "Content-Disposition", Juango.content_disposition("redirects.csv"; attachment = true))
    r
end

function redirects_index_view(req::Request; results_only::Bool = false)
    require_redirects_app()
    require_redirect_permission(req, "add", "change", "delete")
    qs, ordering, q = redirects_queryset(req)
    export_format = get(req.GET, "export", "")
    req.method == "POST" && export_format in ("csv", "xlsx") && return redirects_export(qs, export_format)
    paginator = Juango.Paginator(qs, 20)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    index = redirects_url("index")
    columns = Any[Dict("label" => gettext(l), "url" => index * images_query_with(req, "ordering" => (ordering == k ? "-" * k : k), "p" => nothing),
                       "sorted" => ordering == k ? "asc" : ordering == "-" * k ? "desc" : nothing) for (l, k) in REDIRECT_SORT_COLUMNS]
    function row(r)
        s, p = r.site, r.redirect_page         # (both read, so their select_related is used)
        Dict{String,Any}("redirect" => r, "old_path" => r.old_path, "edit_url" => redirects_url("edit"; redirect_id = r.id),
                         "delete_url" => redirects_url("delete"; redirect_id = r.id), "site" => s === nothing ? "" : string(s),
                         "target" => p === nothing ? r.redirect_link : admin_display_title(specific(p)),
                         "target_url" => p === nothing ? nothing : admin_url("edit"; page_id = p.id),
                         "type" => is_permanent_display(r), "is_permanent" => r.is_permanent)
    end
    rows = Any[row(r) for r in page_obj.object_list]
    sites = Any[Dict("id" => s.id, "label" => string(s), "selected" => get(req.GET, "site", "") == string(s.id)) for s in objects(Site)]
    ctx = (; redirects = collect(page_obj.object_list), object_list = qs, rows = rows, page_obj = page_obj, paginator = paginator,
           query_string = q, ordering = ordering, columns = columns, sites = sites, is_permanent = get(req.GET, "is_permanent", ""),
           results_url = redirects_url("index_results"), add_url = redirects_url("add"), import_url = redirects_url("start_import"),
           prev_url = page_obj.has_previous ? images_query_with(req, "p" => page_obj.number - 1) : nothing,
           next_page_url = page_obj.has_next ? images_query_with(req, "p" => page_obj.number + 1) : nothing,
           can_add = user_has_permission(redirects_policy(), req.user, "add"), breadcrumbs = redirect_breadcrumbs())
    results_only ? render_admin(req, "redirects/index_results.html", gettext("Redirects"); ctx...) :
                   render_admin(req, "redirects/index.html", gettext("Redirects"); ctx...)
end
redirects_index_results_view(req::Request) = redirects_index_view(req; results_only = true)

# --- adding, editing and deleting -----------------------------------------------------------------------------------

function redirects_add_view(req::Request)
    require_redirects_app()
    require_redirect_permission(req, "add")
    if req.method == "POST"
        form = redirect_form(; data = req.POST)
        if Juango.is_valid(form)
            r = atomic() do            # (logged as Wagtail's generic CreateView does)
                o = save!(form); log_action(o, "wagtail.create"; user = req.user, content_changed = true); o
            end
            purge_urls_from_cache(redirect_old_links(r))             # (the frontend cache: frontend_cache/utils.jl)
            Juango.Messages.success!(req, fmt("Redirect '%(redirect_title)s' added.", (; redirect_title = r.old_path)); fail_silently = true)
            return redirect_to(redirects_url("index"))
        end
        Juango.Messages.error!(req, gettext("The redirect could not be created due to errors."); fail_silently = true)
    else
        form = redirect_form()
    end
    render_admin(req, "redirects/add.html", gettext("Add redirect"); form = form, form_html = SafeString(image_form_html(form)),
                 breadcrumbs = redirect_breadcrumbs(gettext("Add redirect")))
end

function redirects_edit_view(req::Request; redirect_id)
    require_redirects_app()
    r = admin_redirect(redirect_id)
    require_redirect_permission(req, "change")
    if req.method == "POST"
        form = redirect_form(; data = req.POST, instance = r)
        if Juango.is_valid(form)
            changed = Juango.has_changed(form)
            root_paths = site_root_paths()
            old_links = redirect_old_links(r, root_paths)                 # (purged with the new ones, as Wagtail's)
            r = atomic() do            # (logged as Wagtail's generic EditView does)
                o = save!(form); log_action(o, "wagtail.edit"; user = req.user, content_changed = changed); o
            end
            purge_urls_from_cache(union(old_links, redirect_old_links(r, root_paths)))
            Juango.Messages.success!(req, fmt("Redirect '%(redirect_title)s' updated.", (; redirect_title = r.old_path)); fail_silently = true)
            return redirect_to(redirects_url("index"))
        end
        Juango.Messages.error!(req, gettext("The redirect could not be saved due to errors."); fail_silently = true)
    else
        form = redirect_form(; instance = r)
    end
    render_admin(req, "redirects/edit.html", r.old_path; redirect = r, form = form, form_html = SafeString(image_form_html(form)),
                 delete_url = redirects_url("delete"; redirect_id = r.id),
                 can_delete = user_has_permission(redirects_policy(), req.user, "delete"), breadcrumbs = redirect_breadcrumbs(r.old_path))
end

function redirects_delete_view(req::Request; redirect_id)
    require_redirects_app()
    r = admin_redirect(redirect_id)
    require_redirect_permission(req, "delete")
    if req.method == "POST"
        title = r.old_path
        atomic() do                    # (logged before it goes, as Wagtail's generic DeleteView)
            log_action(r, "wagtail.delete"; user = req.user, deleted = true)
            Juango.delete!(r)
        end
        purge_urls_from_cache(redirect_old_links(r))
        Juango.Messages.success!(req, fmt("Redirect '%(redirect_title)s' deleted.", (; redirect_title = title)); fail_silently = true)
        return redirect_to(redirects_url("index"))
    end
    render_admin(req, "redirects/confirm_delete.html", fmt("Delete redirect %(title)s", (; title = r.old_path)); redirect = r,
                 breadcrumbs = redirect_breadcrumbs(r.old_path))
end

# --- importing (Wagtail's start_import and process_import) -----------------------------------------------------------

"A storage's bytes as a format reads them (text for CSV and TSV)."
storage_dataset(fmt, data) = create_dataset(fmt, is_binary_format(fmt) ? data : utf8_text(data))

function redirects_start_import_view(req::Request)
    require_redirects_app()
    require_redirect_permission(req, "add")
    exts = get_supported_extensions()
    if req.method == "POST"
        form = redirect_import_form(exts; data = req.POST, files = req.FILES)
        valid = Juango.is_valid(form)
    else
        form, valid = redirect_import_form(exts), false
    end
    if isempty(req.FILES) || !valid
        return render_admin(req, "redirects/choose_import_file.html", gettext("Import redirects"); form = form,
                            form_html = SafeString(image_form_html(form)), breadcrumbs = redirect_breadcrumbs(gettext("Import redirects")))
    end
    upload = form.cleaned_data[:import_file]
    ext = lstrip(splitext(upload.name)[2], '.')
    if !(ext in exts)
        Juango.Messages.error!(req, fmt("File format of type \"%(extension)s\" is not supported.", (; extension = ext)); fail_silently = true)
        return redirect_to(redirects_url("start_import"))
    end
    fmt_ = get_format_by_extension(ext)
    storage = write_to_file_storage(upload, fmt_)
    dataset = try
        storage_dataset(fmt_, storage_read(storage))
    catch e
        e isa InterruptException && rethrow()
        if e isa RedirectImportDecodeError
            Juango.Messages.error!(req, fmt("Imported file has a wrong encoding: %(error_message)s.", (; error_message = e.msg)); fail_silently = true)
        else
            Juango.Messages.error!(req, fmt("%(error)s encountered while trying to read file: %(filename)s.",
                                            (; error = string(nameof(typeof(e))), filename = upload.name)); fail_silently = true)
        end
        return redirect_to(redirects_url("start_import"))
    end
    initial = Dict{Symbol,Any}(:import_file_name => storage.name,
                               :input_format => string(findfirst(f -> typeof(f) === typeof(fmt_), get_import_formats()) - 1))
    form = confirm_import_form(dataset.headers; initial = initial)
    render_admin(req, "redirects/confirm_import.html", gettext("Confirm import"); form = form, dataset = dataset,
                 form_html = SafeString(image_form_html(form)), breadcrumbs = redirect_breadcrumbs(gettext("Import redirects")))
end

function redirects_process_import_view(req::Request)
    require_redirects_app()
    require_redirect_permission(req, "add")
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    management = confirm_import_management_form(; data = req.POST)
    Juango.is_valid(management) ||
        throw(Juango.BadRequest("Invalid management form, data is missing or has been tampered with: " * form_errors_text(management)))
    formats = get_import_formats()
    n = tryparse(Int, string(management.cleaned_data[:input_format]))
    (n === nothing || !(0 <= n < length(formats))) && throw(Juango.BadRequest("Invalid input format"))
    fmt_ = formats[n+1]
    storage = get_file_storage()(; name = string(management.cleaned_data[:import_file_name]))
    data = try
        storage_read(storage)
    catch e
        e isa InterruptException && rethrow()
        throw(Juango.BadRequest("The import file is missing"))
    end
    data === nothing && throw(Juango.BadRequest("The import file is missing"))
    dataset = storage_dataset(fmt_, data)
    # (the form shows the values as given: its hidden values are signed again)
    initial = Dict{Symbol,Any}(k => management.cleaned_data[k] for k in IMPORT_SIGNED_FIELDS)
    form = confirm_import_form(dataset.headers; data = req.POST, initial = initial)
    if !Juango.is_valid(form)
        return render_admin(req, "redirects/confirm_import.html", gettext("Confirm import"); form = form, dataset = dataset,
                            form_html = SafeString(image_form_html(form)), breadcrumbs = redirect_breadcrumbs(gettext("Import redirects")))
    end
    cd = form.cleaned_data
    summary = create_redirects_from_dataset(dataset, parse(Int, cd[:from_index]), parse(Int, cd[:to_index]), cd[:permanent] === true,
                                            get(cd, :site, nothing))
    storage_remove!(storage)
    if summary.errors_count > 0
        return render_admin(req, "redirects/import_summary.html", gettext("Summary"); import_summary = summary,
                            form = redirect_import_form(get_supported_extensions()), breadcrumbs = redirect_breadcrumbs(gettext("Import redirects")))
    end
    total = summary.total
    Juango.Messages.success!(req, Juango.interpolate(Juango.ngettext("Imported %(total)d redirect", "Imported %(total)d redirects", total),
                                                     Dict{String,Any}("total" => total)); fail_silently = true)
    redirect_to(redirects_url("index"))
end

# --- the URLs -------------------------------------------------------------------------------------------------------

function cms_redirect_admin_urls(v)
    Any[
        Juango.path("redirects/", v(redirects_index_view); name = "redirects_index"),
        Juango.path("redirects/results/", v(redirects_index_results_view); name = "redirects_index_results"),
        Juango.path("redirects/add/", v(redirects_add_view); name = "redirects_add"),
        Juango.path("redirects/<int:redirect_id>/", v(redirects_edit_view); name = "redirects_edit"),
        Juango.path("redirects/<int:redirect_id>/delete/", v(redirects_delete_view); name = "redirects_delete"),
        Juango.path("redirects/import/", v(redirects_start_import_view); name = "redirects_start_import"),
        Juango.path("redirects/import/process/", v(redirects_process_import_view); name = "redirects_process_import"),
    ]
end
