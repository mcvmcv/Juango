# --- the editor's preview panel (Wagtail's PreviewSidePanel) -----------------------------------------------------------
#
# The page and snippet editors show a previewable object's preview in a side panel: an iframe of the preview view
# (views.jl's `preview_view`, viewsets.jl's `viewset_preview_view`), which the panel's script (includes/preview_js.html)
# sends the form's data to as it changes, WAGTAIL_AUTO_UPDATE_PREVIEW_INTERVAL milliseconds after the last change (500 by
# default; 0 updates it only when its refresh button is pressed). The panel offers the object's `preview_modes` and
# `preview_sizes` (mixins.jl), starting with its `default_preview_mode` and `default_preview_size`.

"How long after a change the preview panel updates, in milliseconds (`WAGTAIL_AUTO_UPDATE_PREVIEW_INTERVAL`; 0: never by itself)."
auto_update_preview_interval() = Int(get(settings, :WAGTAIL_AUTO_UPDATE_PREVIEW_INTERVAL, 500))

"""
The preview panel's context for an object (`preview_enabled` false when it has no preview modes): its preview URL, its
modes and sizes, the defaults, and the update interval.
"""
function preview_panel_context(@nospecialize(obj), preview_url)
    modes = preview_modes(obj)
    isempty(modes) && return (; preview_enabled = false, preview_url = nothing, preview_modes = Any[])
    (; preview_enabled = true, preview_url = preview_url,
     preview_modes = Any[Dict("name" => n, "label" => l) for (n, l) in modes], has_multiple_modes = length(modes) > 1,
     default_preview_mode = default_preview_mode(obj), preview_sizes = preview_sizes(obj), default_preview_size = default_preview_size(obj),
     auto_update_interval = auto_update_preview_interval())
end

"Clearing an editor's preview data (Wagtail's PreviewOnEdit.delete, when the editor is left): `{\"success\": true}`."
function clear_preview_data(req, key)
    haskey(req.session, key) && delete!(req.session, key)
    Juango.JsonResponse(Dict("success" => true))
end

"Keep an editor's preview data (the form's data as pairs) under `key`."
store_preview_data!(req, key, data) = (req.session[key] = data; nothing)
"An editor's preview data under `key`, or nothing."
preview_data(req, key) = get(req.session, key, nothing)
