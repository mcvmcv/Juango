# The editors' preview data (Wagtail's wagtail.admin.models FormState): the last valid data of a create or edit form a
# user previewed, a row per user and object (and parent, for a page being added), so a signed-cookie session stays small
# and a preview survives the session. Rows not updated for FORM_STATE_STALE_TIMEOUT (24 hours) are deleted when the next
# preview data is kept.

"""
A form's preview data for a user and an object (Wagtail's FormState): `data` is the form's data (JSON: a list of
`[name, value]` pairs), `object_id` the object's key ("" while it's being created), `parent_object_id` its parent's (a
page being added; "" otherwise).
"""
@model struct FormState
    data = TextField()
    user = ForeignKey(:__user_model__; on_delete = :CASCADE, related_name = :cms_form_states)
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"))
    object_id = CharField(max_length = 255)          # (as Wagtail's: "" isn't a value a form would take)
    parent_object_id = CharField(max_length = 255)
    last_updated_at = DateTimeField()
    Meta(table = "cms_formstate", app_label = "cms", ordering = ["-last_updated_at"],
         indexes = [Index(fields = ["user", "content_type", "object_id", "parent_object_id"], name = "cms_formstate_user_idx")],
         verbose_name = "form state")
end

"How long preview data is kept without being updated (Wagtail's FormState.STALE_TIMEOUT)."
const FORM_STATE_STALE_TIMEOUT = Dates.Hour(24)

"""
What an editor's preview data belongs to: the content type of the object's model, its key ("" while it's being created)
and its parent's key (a page being added; "" otherwise).
"""
struct PreviewTarget
    content_type_id::Int
    object_id::String
    parent_object_id::String
end
PreviewTarget(@nospecialize(T::Type), object_id, parent_object_id = "") =
    PreviewTarget(get_for_model(T).id, object_id === nothing ? "" : string(object_id), parent_object_id === nothing ? "" : string(parent_object_id))

"The rows of a user's preview data for a target (Wagtail's `FormState.objects.for_preview`), the latest first."
form_states_for(user, t::PreviewTarget) =
    filter(objects(FormState); user_id = user.pk, content_type_id = t.content_type_id, object_id = t.object_id, parent_object_id = t.parent_object_id)
"The preview data not updated for FORM_STATE_STALE_TIMEOUT (Wagtail's `FormState.objects.stale()`)."
stale_form_states() = filter(objects(FormState); last_updated_at__lt = timezone_now() - FORM_STATE_STALE_TIMEOUT)

"Keep an editor's preview data (the form's data as pairs) for the target, the stale rows deleted first (Wagtail's PreviewOnEdit.post)."
function store_preview_data!(req, t::PreviewTarget, data)
    delete!(stale_form_states())
    json = Juango.JSON.json(data)
    row = first(form_states_for(req.user, t))
    if row === nothing
        create(FormState; user_id = req.user.pk, content_type_id = t.content_type_id, object_id = t.object_id,
               parent_object_id = t.parent_object_id, data = json, last_updated_at = timezone_now())
    else
        row.data = json
        row.last_updated_at = timezone_now()
        save!(row)
    end
    nothing
end
"An editor's preview data for the target (pairs), or nothing."
function preview_data(req, t::PreviewTarget)
    row = first(form_states_for(req.user, t))
    row === nothing ? nothing : Juango.JSON.parse(row.data)
end
"Forget an editor's preview data (Wagtail's PreviewOnEdit.delete, when the editor is left): `{\"success\": true}`."
function clear_preview_data(req, t::PreviewTarget)
    delete!(form_states_for(req.user, t))
    Juango.JsonResponse(Dict("success" => true))
end
