# Autosave (Wagtail's autosave of the page and snippet editors): the editor posts its form by itself a moment after a change
# (`WAGTAIL_AUTOSAVE_INTERVAL` milliseconds, Wagtail's default 500; 0 turns it off) with `Accept: application/json`, and
# the create and edit views answer with JSON instead of a page: the new revision's id and timestamp, the fields the form
# should update (new child objects' ids), and `html`, the parts of the page that changed as `<template
# data-controller="w-teleport">` partials (Wagtail's edit_partials.html: the status side panel, the breadcrumbs, the
# title). The form carries the revision it was loaded with (`loaded_revision_id`, `loaded_revision_created_at`); a save
# that would replace a newer revision is refused (`invalid_revision`). Once autosave has made a revision, the next ones
# overwrite it (`overwrite_revision_id`) instead of adding one each time. A create view that autosaves becomes the
# edit view: its JSON has the edit URL and `hydrate_url` (`?_w_hydrate_create_view=1`), the partials the create view
# didn't have (the header buttons, the history link, the loaded revision's inputs).

"`WAGTAIL_AUTOSAVE_INTERVAL`: how long (ms) after a change the editor saves by itself; 0 or less: autosave is off."
autosave_interval() = Int(get(settings, :WAGTAIL_AUTOSAVE_INTERVAL, 500))
autosave_enabled() = autosave_interval() > 0

"A revision's timestamp as the editor's form carries it (Wagtail's `created_at.isoformat()`)."
revision_created_at_iso(rev) = rev === nothing ? "" : string(rev.created_at)
"An object's latest revision (read again: its timestamp as the database keeps it), or nothing."
function latest_revision_of(@nospecialize(obj))
    rid = hasproperty(obj, :latest_revision_id) ? obj.latest_revision_id : nothing
    rid === nothing ? nothing : first(filter(objects(Revision); id = rid))
end

"""
Whether the form was loaded from (or autosaved as) a revision older than the latest (Wagtail's `is_out_of_date`): an
`overwrite_revision_id` that isn't the latest, or a `loaded_revision_id`/`loaded_revision_created_at` that aren't the
latest's (an autosave of another session overwrote it since).
"""
function revision_out_of_date(req, latest)
    latest === nothing && return false
    lid = string(latest.id)
    ow = strip(get(req.POST, "overwrite_revision_id", ""))
    isempty(ow) || return ow != lid
    loaded = strip(get(req.POST, "loaded_revision_id", ""))
    isempty(loaded) && return false
    loaded != lid && return true
    get(req.POST, "loaded_revision_created_at", "") != revision_created_at_iso(latest)
end
const OUTDATED_REVISION_MESSAGE = "Saving will overwrite a newer version."
outdated_revision_error() = json_error("invalid_revision", gettext(OUTDATED_REVISION_MESSAGE))

"The revision of `obj` the form's `overwrite_revision_id` names (nothing: none named); a PermissionDenied if there's no such revision."
function overwrite_revision_of(req, @nospecialize(obj))
    ow = strip(get(req.POST, "overwrite_revision_id", ""))
    isempty(ow) && return nothing
    id = tryparse(Int, ow)
    rev = id === nothing ? nothing : first(filter(object_revisions(obj); id = id))
    rev === nothing && throw(Juango.PermissionDenied(gettext("Cannot overwrite a revision that does not exist.")))
    rev
end

"Whether the request is the edit view rendered as the partials a create view takes once it has autosaved (`?_w_hydrate_create_view=1`)."
hydrating(req) = !isempty(get(req.GET, "_w_hydrate_create_view", ""))

"A JSON response with the partials' HTML (`html`), the partials' templates and context recorded on it for the test client."
function json_with_partials(d::Dict{String,Any}, partials)
    d["html"] = String(copy(partials.body))
    r = Juango.JsonResponse(d)
    append!(r.templates, partials.templates)
    r.context = partials.context
    r
end
"The JSON of an autosave's revision (Wagtail's `revision_id`, `revision_created_at`)."
function autosave_revision_json!(d, rev)
    rev === nothing && return d
    fresh = something(first(filter(objects(Revision); id = rev.id)), rev)
    d["revision_id"] = fresh.id
    d["revision_created_at"] = revision_created_at_iso(fresh)
    d
end
"The editor's comments as the JSON responses give them (Wagtail's `serialize_comments`): none until there are comments."
editor_comments_json(req, @nospecialize(page)) = Dict{String,Any}("comments" => Any[], "user" => string(req.user.pk), "authors" => Dict{String,Any}())

"""
The fields of a saved form the editor should update (Wagtail's `get_field_updates_for_resave`): the new child objects' ids
and the formsets' INITIAL_FORMS (nested ones too), so the next save edits them instead of adding them again.
"""
function form_field_updates(form)
    updates = Dict{String,Any}()
    form isa ClusterForm || return updates
    for (name, cfs) in cf_formsets_pairs(form)
        n = 0
        for row in cfs.forms
            c = row.form.instance
            (c === nothing || c.pk === nothing) && continue
            n += 1
            string(get(row.form.initial, :id, "")) == string(c.pk) || (updates[row.form.prefix * "-id"] = string(c.pk))
            row isa ClusterForm && merge!(updates, form_field_updates(row))        # (a child's own children)
        end
        init = cfs.formset.prefix * "-INITIAL_FORMS"
        string(n) == string(get(form.form.data === nothing ? Dict() : form.form.data, init, "")) || (updates[init] = string(n))
    end
    updates
end

# --- pages ----------------------------------------------------------------------------------------------------------

"""
The page editor's partials (Wagtail's pages/edit_partials.html): the status side panel, the breadcrumbs and the title; for
a hydrated create view also the preview panel (with the edit view's preview URL), the header buttons, the history link and
the loaded revision's inputs.
"""
function render_page_partials(req, real; nxt = nothing)
    perms = page_permissions(real, req.user)
    T = typeof(real)
    parent = specific(get_parent(real))
    page = latest_revision_as_object(real)
    form = page_form(T; instance = page, parent_page = parent)
    panels = Any[Dict{String,Any}("name" => "status", "template" => "cms/admin/pages/side_panel_status.html")]
    hydrating(req) && is_previewable(real) && push!(panels, Dict{String,Any}("name" => "preview", "template" => "cms/admin/includes/preview_panel.html"))
    render_edit_form(req, "includes/edit_partials.html", form, T, page, parent; nxt, locked_for_user = page_locked(perms),
                     side_panels = panels, header_buttons_template = "cms/admin/pages/header_buttons.html",
                     history_url = admin_url("history"; page_id = real.id), hydrate_create_view = hydrating(req),
                     edit_extras(req, real, perms)...)
end
"The page editor's JSON after a save (Wagtail's create and edit views' JSON responses)."
function page_json_success(req, @nospecialize(page), form, rev; creating::Bool, nxt = nothing)
    d = Dict{String,Any}("success" => true, "pk" => page.pk, "field_updates" => form_field_updates(form),
                         "comments" => editor_comments_json(req, page))
    autosave_revision_json!(d, rev)
    edit = admin_url("edit"; page_id = page.id)
    if creating
        d["url"] = edit
        d["hydrate_url"] = edit * "?_w_hydrate_create_view=1"
        return Juango.JsonResponse(d)
    end
    json_with_partials(d, render_page_partials(req, admin_page(page.id); nxt))
end

# --- snippets and other models' viewsets ---------------------------------------------------------------------------------

"A viewset's edit view partials (Wagtail's generic/edit_partials.html): the status side panel, the breadcrumbs, the titles."
function render_viewset_partials(vs::ModelViewSet, req, @nospecialize(live_obj))
    T = vs.model
    obj = is_revision_model(T) ? latest_revision_as_object(live_obj) : live_obj
    form = viewset_form(vs; instance = obj)
    extras = viewset_edit_extras(vs, req, live_obj, nothing)
    title = fmt("Editing %(model_name)s: %(object)s", (; model_name = viewset_model_name(vs), object = latest_str(live_obj)))
    render_admin(req, "includes/edit_partials.html", title; viewset_form_context(vs, req, form, obj; creating = false, extras...)...,
                 side_panels = Any[Dict{String,Any}("name" => "status", "template" => "cms/admin/generic/side_panel_status.html")],
                 header_buttons_template = "cms/admin/generic/header_buttons.html", form_title_heading = latest_str(live_obj),
                 hydrate_create_view = hydrating(req))
end
