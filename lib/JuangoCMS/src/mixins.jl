# --- revisions, drafts, locking and previews for any model (Wagtail's RevisionMixin, DraftStateMixin, LockableMixin,
# PreviewableMixin) ------------------------------------------------------------------------------------------------------
#
#     @model struct Banner <: DraftStateMixin          # live/draft, revisions; LockableDraftStateMixin adds locking
#         text = TextField()
#     end
#     rev = save_revision!(banner; user = u)           # a draft: banner.has_unpublished_changes, the row unchanged
#     publish!(rev); unpublish!(banner)                # or publish!(banner): a revision of its current values
#     lock_page!(banner, u)                            # (the lock functions take any lockable object)
#
# A Julia type has one supertype, so the mixins that go together are abstract models of their own: `RevisionMixin`,
# `DraftStateMixin` (it needs revisions, as Wagtail's, so it's a `RevisionMixin`), `LockableMixin`, and with both
# `LockableRevisionMixin` and `LockableDraftStateMixin`. A multi-table child of such a model isn't a Julia subtype of it,
# so ask `is_revision_model(T)`, `is_draftstate_model(T)` and `is_lockable_model(T)` rather than `<:`. A revision of an
# object is a `Revision` as a page's is: its content type, its base content type (the topmost concrete model of a
# multi-table lineage) and its key as text. Previews come from methods: `JuangoCMS.is_previewable_model(::Type{T}) = true`
# and `JuangoCMS.preview_template(obj::T, req, mode)` (`preview_modes`, `default_preview_mode` and `preview_context`
# have defaults).

"Revisions for a model that isn't a page (Wagtail's RevisionMixin): its `latest_revision`."
@abstract_model struct RevisionMixin
    latest_revision = ForeignKey(Revision; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                                 related_name = Symbol("+"), verbose_name = "latest revision")
end
"Live and draft versions, and scheduled publishing (Wagtail's DraftStateMixin, with RevisionMixin)."
@abstract_model struct DraftStateMixin <: RevisionMixin
    live = BooleanField(default = true, editable = false, verbose_name = "live")
    has_unpublished_changes = BooleanField(default = false, editable = false, verbose_name = "has unpublished changes")
    first_published_at = DateTimeField(null = true, blank = true, db_index = true, verbose_name = "first published at")
    last_published_at = DateTimeField(null = true, editable = false, verbose_name = "last published at")
    live_revision = ForeignKey(Revision; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                               related_name = Symbol("+"), verbose_name = "live revision")
    go_live_at = DateTimeField(null = true, blank = true, verbose_name = "go live date/time")
    expire_at = DateTimeField(null = true, blank = true, verbose_name = "expiry date/time")
    expired = BooleanField(default = false, editable = false, verbose_name = "expired")
end
"Locking an object for editing by others (Wagtail's LockableMixin)."
@abstract_model struct LockableMixin
    locked = BooleanField(default = false, editable = false, verbose_name = "locked")
    locked_at = DateTimeField(null = true, editable = false, verbose_name = "locked at")
    locked_by = ForeignKey(:__user_model__; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                           related_name = Symbol("+"), verbose_name = "locked by")
end
"`RevisionMixin` and `LockableMixin` together."
@abstract_model struct LockableRevisionMixin <: RevisionMixin
    locked = BooleanField(default = false, editable = false, verbose_name = "locked")
    locked_at = DateTimeField(null = true, editable = false, verbose_name = "locked at")
    locked_by = ForeignKey(:__user_model__; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                           related_name = Symbol("+"), verbose_name = "locked by")
end
"`DraftStateMixin` and `LockableMixin` together."
@abstract_model struct LockableDraftStateMixin <: DraftStateMixin
    locked = BooleanField(default = false, editable = false, verbose_name = "locked")
    locked_at = DateTimeField(null = true, editable = false, verbose_name = "locked at")
    locked_by = ForeignKey(:__user_model__; null = true, blank = true, editable = false, on_delete = :SET_NULL,
                           related_name = Symbol("+"), verbose_name = "locked by")
end

lineage_has(@nospecialize(T), @nospecialize(A)) = T isa Type && T <: Model && any(L -> L <: A, Juango.lineage(T))
"`is_revision_model(T)`: a model with revisions that isn't a page (it or a multi-table parent is a `RevisionMixin`)."
is_revision_model(@nospecialize(T)) = lineage_has(T, RevisionMixin)
"`is_draftstate_model(T)`: a model with live and draft versions (a `DraftStateMixin`)."
is_draftstate_model(@nospecialize(T)) = lineage_has(T, DraftStateMixin)
"`is_lockable_model(T)`: a model that can be locked (a `LockableMixin`, `LockableRevisionMixin` or `LockableDraftStateMixin`)."
is_lockable_model(@nospecialize(T)) =
    lineage_has(T, LockableMixin) || lineage_has(T, LockableRevisionMixin) || lineage_has(T, LockableDraftStateMixin)

"""
    is_previewable_model(T) -> Bool

Whether a model can be previewed (Wagtail's PreviewableMixin): false unless a method says so,
`JuangoCMS.is_previewable_model(::Type{Banner}) = true`, with `preview_template` (and maybe `preview_modes`,
`default_preview_mode`, `preview_context`) for its objects. A multi-table child of a previewable model is previewable.
"""
is_previewable_model(@nospecialize(T)) = false
previewable_model(@nospecialize(T)) = T isa Type && T <: Model && any(is_previewable_model, Juango.lineage(T))
"`preview_modes(obj)`: the object's preview modes, `(name, label)` pairs (Wagtail's; none: it can't be previewed)."
preview_modes(@nospecialize(obj)) = Tuple{String,String}[("", gettext("Default"))]
"`default_preview_mode(obj)`: the mode a preview starts in (the first)."
default_preview_mode(@nospecialize(obj)) = (ms = preview_modes(obj); isempty(ms) ? "" : first(first(ms)))
"The preview sizes an object offers by default (Wagtail's DEFAULT_PREVIEW_SIZES): mobile, tablet and desktop."
default_preview_sizes() = [Dict{String,Any}("name" => "mobile", "icon" => "mobile-alt", "device_width" => 375, "label" => gettext("Preview in mobile size")),
                           Dict{String,Any}("name" => "tablet", "icon" => "tablet-alt", "device_width" => 768, "label" => gettext("Preview in tablet size")),
                           Dict{String,Any}("name" => "desktop", "icon" => "desktop", "device_width" => 1280, "label" => gettext("Preview in desktop size"))]
"`preview_sizes(obj)`: the preview panel's sizes, dicts of `name`, `icon`, `device_width` and `label` (Wagtail's)."
preview_sizes(@nospecialize(obj)) = default_preview_sizes()
"`default_preview_size(obj)`: the size the preview panel starts with (the first's name)."
default_preview_size(@nospecialize(obj)) = (ss = preview_sizes(obj); isempty(ss) ? "" : string(first(ss)["name"]))
"""
`page_preview_template(page, req, mode)`: the template a page's preview in `mode` renders with its context (Wagtail's
`get_preview_template`); `nothing` (the default) serves the page as the site would (`serve`).
"""
page_preview_template(@nospecialize(page), req, mode) = nothing
"`is_previewable(obj)`: the object has preview modes (Wagtail's `is_previewable`)."
is_previewable(@nospecialize(obj)) = !isempty(preview_modes(obj))
"`preview_template(obj, req, mode)`: the template its preview renders (define it for a previewable model)."
preview_template(@nospecialize(obj), req, mode) =
    throw(ImproperlyConfigured("$(nameof(typeof(obj))) must define JuangoCMS.preview_template(obj, req, mode) to be previewed"))
"`preview_context(obj, req, mode)`: the preview template's context (`object` and `request`)."
preview_context(@nospecialize(obj), req, mode) = Dict{String,Any}("object" => obj, "request" => req)
"`serve_object_preview(obj, req, mode)`: the object's preview (Wagtail's `serve_preview`), its template with its context."
function serve_object_preview(@nospecialize(obj), req, mode)
    req.meta[:cms_is_preview] = true
    Juango.render(req, preview_template(obj, req, mode), preview_context(obj, req, mode))
end

# --- revisions of objects ---------------------------------------------------------------------------------------------

"The base content type of a model's revisions (Wagtail's `get_base_content_type`): its topmost concrete model's."
function base_content_type(@nospecialize(T))
    as = Juango.ancestors(T)
    get_for_model(isempty(as) ? Juango.concrete_model(T) : last(as))
end

"""
    object_revisions(obj) -> QuerySet

The revisions of an object that isn't a page (Wagtail's `obj.revisions`), not ordered (`order_by(..., "-created_at")`
for the latest first).
"""
object_revisions(@nospecialize(obj)) =
    filter(objects(Revision); base_content_type = base_content_type(typeof(obj)), object_id = Juango.pk_string(obj))

"The object's text in the editor: the latest revision's (a draft's) for a draft-state model, its own, else `<Model> object (pk)` (Wagtail's `get_latest_str`)."
function latest_str(@nospecialize(obj))
    s = if is_page(obj)
        admin_display_title(obj)
    elseif is_draftstate_model(typeof(obj)) && obj.latest_revision_id !== nothing
        r = first(filter(objects(Revision); id = obj.latest_revision_id))
        r === nothing ? string(obj) : r.object_str
    else
        string(obj)
    end
    isempty(strip(s)) ? Juango.interpolate(gettext("%(classname)s object (%(id)s)"),
                                           Dict{String,Any}("classname" => string(nameof(typeof(obj))), "id" => obj.pk)) : s
end

function save_object_revision!(@nospecialize(obj::Model); user = nothing, approved_go_live_at = nothing, changed::Bool = true,
                               clean::Bool = true, previous_revision = nothing, overwrite_revision = nothing, log_action = false)
    T = typeof(obj)
    is_revision_model(T) || throw(ArgumentError("$(nameof(T)) has no revisions: make it a RevisionMixin (or DraftStateMixin)"))
    clean && full_clean(obj)
    atomic() do
        if overwrite_revision !== nothing
            latest = obj.latest_revision_id
            overwrite_revision.id == latest || throw(Juango.PermissionDenied(
                fmt("Cannot overwrite a revision that is not the latest for this %(model_name)s.", (; model_name = modelmeta(T).verbose_name))))
            overwrite_revision.user_id == (user === nothing ? nothing : user.id) ||
                throw(Juango.PermissionDenied(gettext("Cannot overwrite a revision that was not created by the current user.")))
            overwrite_revision.created_at = timezone_now()
            overwrite_revision.content = serializable_data(obj)
            overwrite_revision.approved_go_live_at = approved_go_live_at
            overwrite_revision.object_str = string(obj)
            save!(overwrite_revision)
            rev = overwrite_revision
        else
            rev = create(Revision; content_type = get_for_model(T), base_content_type = base_content_type(T),
                         object_id = Juango.pk_string(obj), created_at = timezone_now(), user = user,
                         approved_go_live_at = approved_go_live_at, content = serializable_data(obj), object_str = string(obj))
        end
        obj.latest_revision = rev
        fields = [:latest_revision]
        if changed && is_draftstate_model(T)
            obj.has_unpublished_changes = true
            push!(fields, :has_unpublished_changes)
        end
        save!(obj; update_fields = fields)
        log_revision_saved!(obj, rev, user, changed, log_action, previous_revision, overwrite_revision)     # (audit_log.jl)
        rev
    end
end

"The object a revision is of (the live row, as its own type)."
function revision_content_object(r::Revision)
    T = model_class(get(objects(ContentType); id = r.content_type_id))
    T === nothing && throw(DoesNotExist("The model of revision $(r.id) is gone"))
    o = first(filter(objects(T); pk = Juango.pk_value(T, r.object_id)))
    o === nothing && throw(DoesNotExist("$(nameof(T)) $(r.object_id) of revision $(r.id) is gone"))
    o
end

"""
    with_object_content_json(obj, content) -> obj

A copy of an object (not saved) with a revision's values (Wagtail's `with_content_json` for RevisionMixin and the other
mixins), keeping what belongs to the object as a whole: its key and latest revision; live state, unpublished changes and
first publication (DraftStateMixin); its lock (LockableMixin). Child objects in the revision are held in memory on it.
"""
function with_object_content_json(@nospecialize(live_::Model), content::AbstractDict)
    T = typeof(live_)
    data = Dict{String,Any}(string(k) => v for (k, v) in content)
    data["pk"] = live_.pk isa Juango.UUID ? string(live_.pk) : live_.pk
    known = Set{String}(string(f.name) for f in all_fields(T))
    for r in child_relations(T)
        push!(known, string(r.name))
    end
    for f in child_m2m_relations(T)
        push!(known, string(f.name))
    end
    filter!(p -> p.first == "pk" || p.first in known, data)
    obj = from_serializable_data(T, data)
    # (the object's row is the live one's: saving it updates that row, a natural key too)
    ld = getfield(live_, :_data)::Dict{Symbol,Any}
    haskey(ld, :id) && ((getfield(obj, :_data)::Dict{Symbol,Any})[:id] = ld[:id])
    is_revision_model(T) && (obj.latest_revision_id = live_.latest_revision_id)
    if is_draftstate_model(T)
        obj.live = live_.live
        obj.has_unpublished_changes = live_.has_unpublished_changes
        obj.first_published_at = live_.first_published_at
    end
    if is_lockable_model(T)
        obj.locked = live_.locked
        obj.locked_at = live_.locked_at
        obj.locked_by_id = live_.locked_by_id
    end
    obj
end

function latest_object_revision_as_object(@nospecialize(obj::Model))
    is_draftstate_model(typeof(obj)) && obj.has_unpublished_changes !== true && return obj
    obj.latest_revision_id === nothing && return obj
    r = first(filter(objects(Revision); id = obj.latest_revision_id))
    r === nothing ? obj : with_object_content_json(obj, r.content)
end

"Publish a revision of an object that isn't a page (Wagtail's PublishRevisionAction)."
function publish_object_revision!(rev::Revision; user = nothing, changed::Bool = true, previous_revision = nothing, base = nothing,
                                  log_action = true)
    # (`base`: the object the revision was saved from, whose whole-object values (first publication) it keeps, as
    # Wagtail's revision's cached content object does)
    obj = base === nothing ? revision_object(rev) : with_object_content_json(base, rev.content)
    is_draftstate_model(typeof(obj)) || throw(ArgumentError("$(nameof(typeof(obj))) has no live version: make it a DraftStateMixin"))
    atomic() do
        now_ = timezone_now()
        if obj.go_live_at !== nothing && obj.go_live_at > now_
            obj.has_unpublished_changes = true
            rev.approved_go_live_at = obj.go_live_at
            save!(rev; update_fields = [:approved_go_live_at])
            update!(exclude(object_revisions(obj); id = rev.id); approved_go_live_at = nothing)
            if obj.live_revision_id !== nothing                   # (live already: it stays as it is until then)
                (log_action === false || log_action === nothing) || log_schedule!(obj, rev, user, changed)
                return obj
            end
            obj.live = false
        else
            obj.live = true
            obj.has_unpublished_changes = !is_latest_revision(rev)
            update!(object_revisions(obj); approved_go_live_at = nothing)
        end
        obj.expired = false
        old_title = nothing
        if obj.live
            obj.last_published_at = now_
            obj.live_revision = rev
            obj.first_published_at === nothing && (obj.first_published_at = now_)
            old_title = title_before_publish(obj, rev, previous_revision)
        else
            obj.live_revision = nothing
        end
        save!(obj)
        obj.live && send(published, typeof(obj); instance = obj, revision = rev)
        after_publish_workflow!(obj, user)                                            # (workflows.jl)
        if !(log_action === false || log_action === nothing)                          # (audit_log.jl)
            obj.live ? log_publish!(obj, rev, user, changed, log_action, previous_revision, old_title) :
                       obj.go_live_at !== nothing && log_schedule!(obj, rev, user, changed)
        end
        obj
    end
end

"Unpublish an object that isn't a page (Wagtail's UnpublishAction)."
function unpublish_object!(@nospecialize(obj::Model); set_expired::Bool = false, commit::Bool = true, user = nothing, log_action = true)
    is_draftstate_model(typeof(obj)) || throw(ArgumentError("$(nameof(typeof(obj))) has no live version: make it a DraftStateMixin"))
    obj.live === true || return obj
    obj.live = false
    obj.has_unpublished_changes = true
    obj.live_revision = nothing
    set_expired && (obj.expired = true)
    if commit
        atomic() do
            save!(obj)
            update!(object_revisions(obj); approved_go_live_at = nothing)
        end
    end
    (log_action === false || log_action === nothing) ||
        JuangoCMS.log_action(obj, log_action isa AbstractString ? log_action : "wagtail.unpublish"; user = user)    # (audit_log.jl)
    commit && send(unpublished, typeof(obj); instance = obj)
    obj
end

"The draft-state models in use whose tables exist (for `publish_scheduled`)."
draftstate_models_in_use() =
    Any[T for T in all_models() if !isabstracttype(T) && is_draftstate_model(T) && Juango.model_in_use(T) &&
                                    Juango.concrete_model(T) === T && Juango.table_exists(Juango.backend(), modelmeta(T).table)]

"Deleting an object with revisions deletes them (Wagtail's `_revisions` relation)."
function delete_object_revisions(sender; instance = nothing, kw...)
    (instance isa Model && is_revision_model(typeof(instance)) && !is_page(instance)) || return nothing
    delete!(filter(objects(Revision); content_type = get_for_model(typeof(instance)), object_id = Juango.pk_string(instance)))
    nothing
end

"Sent after an object (a page too) is published: `instance` and `revision` (Wagtail's `published`)."
const published = Signal("published")
"Sent after an object (a page too) is unpublished: `instance` (Wagtail's `unpublished`)."
const unpublished = Signal("unpublished")
