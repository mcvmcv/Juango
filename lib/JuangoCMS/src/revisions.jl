# --- revisions, drafts, publishing and scheduling (Wagtail's Revision, RevisionMixin, DraftStateMixin) -----------
#
#     page.title = "New title"                     # an edit: saved as a revision, the live page unchanged
#     rev = save_revision!(page; user = editor)    # page.has_unpublished_changes, page.draft_title = "New title"
#     publish!(rev)                                # the revision's content becomes the live page
#     page.go_live_at = now() + Day(1); publish!(save_revision!(page))   # scheduled: `publish_scheduled` publishes it
#     unpublish!(page)                             # a draft again
#
# A revision is the page's content as JSON (every field of its type, as the serializers write them), so any
# revision can be shown, compared or published again (a revert).

@model struct Revision
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"), verbose_name = "content type")
    base_content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"), verbose_name = "base content type")
    object_id = CharField(max_length = 255, verbose_name = "object id")
    created_at = DateTimeField(db_index = true, verbose_name = "created at")
    user = ForeignKey(:__user_model__; null = true, blank = true, on_delete = :SET_NULL, related_name = :cms_revisions, verbose_name = "user")
    object_str = TextField(default = "")
    content = JSONField(verbose_name = "content")
    approved_go_live_at = DateTimeField(null = true, blank = true, verbose_name = "approved go live at")
    Meta(table = "cms_revision", app_label = "cms", verbose_name = "revision",
         indexes = [Index(fields = ["content_type", "object_id"], name = "cms_content_object_idx"),
                    Index(fields = ["base_content_type", "object_id"], name = "cms_base_content_object_idx")])
end
Base.show(io::IO, r::Revision) = print(io, '"', r.object_str, "\" at ", r.created_at)

"`page_revisions(page)`: the page's revisions, the latest first."
page_revisions(@nospecialize(page)) =
    order_by(filter(objects(Revision); base_content_type = get_for_model(Page), object_id = string(page.id)), "-created_at", "-id")

"`revision_page(rev)`: the page a revision is of (the live row, as its own type)."
revision_page(r::Revision) = specific(get(objects(Page); id = parse(Int, r.object_id)))

"`is_latest_revision(rev)`: no later revision of its page (an unsaved one is the latest)."
function is_latest_revision(r::Revision)
    r.id === nothing && return true
    latest = first(order_by(filter(objects(Revision); base_content_type_id = r.base_content_type_id, object_id = r.object_id), "-created_at", "-id"))
    latest !== nothing && latest.id == r.id
end
"`previous_revision(rev)`, `next_revision(rev)`: the page's revision before or after it, or nothing."
previous_revision(r::Revision) = first(order_by(filter(objects(Revision), Q(base_content_type_id = r.base_content_type_id, object_id = r.object_id) &
    (Q(created_at__lt = r.created_at) | Q(created_at = r.created_at, id__lt = r.id))), "-created_at", "-id"))
next_revision(r::Revision) = first(order_by(filter(objects(Revision), Q(base_content_type_id = r.base_content_type_id, object_id = r.object_id) &
    (Q(created_at__gt = r.created_at) | Q(created_at = r.created_at, id__gt = r.id))), "created_at", "id"))

# --- a page's content as JSON, and back ------------------------------------------------------------------------------

"""
    page_content(page) -> Dict

The page's field values as JSON (Wagtail's `serializable_data`): every field of its own type, written as the
serializers write them, and `pk`; each child relation (ParentalKey) under its accessor's name, a list of its children's
`serializable_data` (`"pk"`, their fields, their own children), and each ParentalManyToManyField as a list of keys.
The children are those the page holds in memory (an edit's), else the saved ones.
"""
function page_content(@nospecialize(page))
    d = serialize_object(page)
    out = Dict{String,Any}(string(k) => v for (k, v) in d["fields"])
    out["pk"] = page.id
    T = typeof(page)
    for rel in child_relations(T)
        out[string(rel.name)] = Any[serializable_data(c) for c in getproperty(page, rel.name)]
    end
    for f in child_m2m_relations(T)
        cluster_serialized(f) || continue
        out[string(f.name)] = Any[c.pk for c in getproperty(page, f.name)]
    end
    cluster_tags_data!(out, page)              # (its ClusterTaggableManagers' tags, by name)
    out
end

# Fields that belong to the page rather than to a revision: kept from the live page when a revision is loaded
# (Wagtail's with_content_json)
const PAGE_KEPT_FIELDS = (:id, :content_type_id, :path, :depth, :numchild, :draft_title, :live, :has_unpublished_changes,
                          :owner_id, :locked, :locked_by_id, :locked_at, :latest_revision_id, :latest_revision_created_at,
                          :first_published_at, :alias_of_id, :translation_key, :locale_id)

"""
    with_content_json(page, content) -> page

A copy of the page (of its own type, not saved) with the field values of `content` (a revision's), keeping what
belongs to the page as a whole: its place in the tree, live state, owner, lock and revision fields. The revision's
child objects and ParentalManyToManyField values are held in memory on it (Wagtail's `from_serializable_data`), so
saving it (as `publish!` does) writes them: children no longer in the revision are deleted. A relation the revision
doesn't have (one added to the type since) keeps the live page's.
"""
function with_content_json(@nospecialize(page), content::AbstractDict)
    live_ = specific(page)
    C = typeof(live_)
    fields = Dict{String,Any}(string(k) => v for (k, v) in content if string(k) != "pk")
    # (fields the revision doesn't have, added to the type since: the live page's values)
    known = Set(string(f.name) for f in all_fields(C))
    filter!(p -> p.first in known, fields)
    obj = Juango.deserialize_one(Dict{String,Any}("model" => Juango.serial_label(C), "pk" => live_.id, "fields" => fields);
                                 ignorenonexistent = true).object
    for k in PAGE_KEPT_FIELDS
        setproperty!(obj, k, getproperty(live_, k))
    end
    set_url_path!(obj, page_parent(live_))
    revision_clusters!(obj, content)
    obj
end

# A revision's child objects (strict about their foreign keys: one whose CASCADE key is gone is dropped, as
# modelcluster's) and ParentalManyToManyField objects, held in memory on the page made from it.
Base.@nospecializeinfer function revision_clusters!(@nospecialize(obj::Model), content::AbstractDict)
    C = typeof(obj)
    for rel in child_relations(C)
        rel.model === Comment && continue        # (the comments are the database's: comments.jl)
        list = get(content, string(rel.name), nothing)
        list isa AbstractVector || continue
        children = Any[]
        for cd in list
            cd isa AbstractDict || continue
            c = from_serializable_data(rel.model, cd; strict_fks = true)
            c === nothing || push!(children, c)
        end
        setproperty!(obj, rel.name, children)
    end
    for f in child_m2m_relations(C)
        ks = get(content, string(f.name), nothing)
        ks isa AbstractVector || continue
        R = Juango.related_model(f)
        setproperty!(obj, f.name, isempty(ks) ? Any[] : collect(Any, filter(base_objects(R); id__in = collect(ks))))
    end
    cluster_tags_from_data!(obj, content)
    obj
end

"`revision_object(rev)`: the page (or other object) as it is in the revision (Wagtail's `revision.as_object()`), not saved."
revision_object(r::Revision) = is_page_revision(r) ? with_content_json(revision_page(r), r.content) :
                                                      with_object_content_json(revision_content_object(r), r.content)
"Whether a revision is a page's (its base content type is Page's)."
is_page_revision(r::Revision) = r.base_content_type_id == get_for_model(Page).id

"`latest_revision_as_object(page)`: the page (or other object with revisions) with its latest draft (itself when it has no unpublished changes)."
function latest_revision_as_object(@nospecialize(page))
    is_page(page) || return latest_object_revision_as_object(page)
    page.has_unpublished_changes === true || return specific(page)
    r = first(page_revisions(page))
    r === nothing ? specific(page) : revision_object(r)
end

# --- saving revisions and publishing -------------------------------------------------------------------------------

"""
    save_revision!(page; user = nothing, approved_go_live_at = nothing, changed = true, clean = true) -> Revision

Save the page's current values as a new revision (Wagtail's `save_revision`). The live page keeps its content:
only `draft_title`, `latest_revision`, `latest_revision_created_at` and (with `changed`) `has_unpublished_changes`
are written. Call it on the page as its own type (`specific(page)`). For another object with revisions (a `RevisionMixin`)
it writes `latest_revision` (and `has_unpublished_changes`). `overwrite_revision` replaces the latest revision, the
user's, instead of adding one (Wagtail's autosave): another is a PermissionDenied.
"""
function save_revision!(@nospecialize(page::Model); user = nothing, approved_go_live_at = nothing, changed::Bool = true,
                        clean::Bool = true, log_action = false, previous_revision = nothing, overwrite_revision = nothing)
    is_page(page) || return save_object_revision!(page; user, approved_go_live_at, changed, clean, previous_revision, overwrite_revision, log_action)
    typeof(page) === specific_class(page) ||
        throw(ArgumentError("save_revision! must be called on the specific version of the page: save_revision!(specific(page))"))
    page.alias_of_id === nothing ||
        throw(ArgumentError("save_revision! was called on an alias page. Revisions are not required for alias pages as they are an exact copy of another page."))
    if clean
        errs = clean_page(page; full = true)
        isempty(errs) || throw(ValidationError(errs))
    end
    atomic() do
        new_comments = save_new_comments!(page)          # (comments.jl)
        rev = if overwrite_revision !== nothing
            # (the revision overwritten must be the page's latest, and the user's: Wagtail's autosave)
            latest = first(values_list(filter(objects(Page); id = page.id), :latest_revision_id; flat = true))
            overwrite_revision.id == latest || throw(Juango.PermissionDenied(
                fmt("Cannot overwrite a revision that is not the latest for this %(model_name)s.", (; model_name = modelmeta(Page).verbose_name))))
            overwrite_revision.user_id == (user === nothing ? nothing : user.id) ||
                throw(Juango.PermissionDenied(gettext("Cannot overwrite a revision that was not created by the current user.")))
            overwrite_revision.created_at = timezone_now()
            overwrite_revision.content = page_content(page)
            overwrite_revision.approved_go_live_at = approved_go_live_at
            overwrite_revision.object_str = string(page)
            save!(overwrite_revision)
            overwrite_revision
        else
            create(Revision; content_type = get_for_model(typeof(page)), base_content_type = get_for_model(Page),
                   object_id = string(page.id), created_at = timezone_now(), user = user,
                   approved_go_live_at = approved_go_live_at, content = page_content(page), object_str = string(page))
        end
        page.latest_revision_created_at = rev.created_at
        page.draft_title = page.title
        page.latest_revision = rev
        fields = [:latest_revision_created_at, :draft_title, :latest_revision]
        changed && (page.has_unpublished_changes = true; push!(fields, :has_unpublished_changes))
        save_page!(page; clean = false, update_fields = fields)
        commit_revision_comments!(page, new_comments, rev)
        log_revision_saved!(page, rev, user, changed, log_action, previous_revision, overwrite_revision)     # (audit_log.jl)
        rev
    end
end

"""
    publish!(rev::Revision; user = nothing, changed = true, previous_revision = nothing) -> page

Make the revision the live page (Wagtail's `revision.publish()`): its content is written to the page, which is
live, with `live_revision`, `last_published_at` and (the first time) `first_published_at` set. A page whose
`go_live_at` is still to come is scheduled instead: the revision gets `approved_go_live_at` and
`publish_scheduled` publishes it then; a live page stays as it is until then. Sends `page_published`.
"""
function publish!(rev::Revision; user = nothing, changed::Bool = true, log_action = true, previous_revision = nothing)
    is_page_revision(rev) || return publish_object_revision!(rev; user, changed, previous_revision, log_action)
    obj = revision_object(rev)
    # (whether the page was live, as the revision remembers its page: Wagtail's cached `content_object`, which an
    # unscheduling's log entry reads)
    get!(instance_cache(rev), :_cms_was_live, obj.live === true)
    atomic() do
        now_ = timezone_now()
        old_title = nothing
        if obj.go_live_at !== nothing && obj.go_live_at > now_
            obj.has_unpublished_changes = true
            rev.approved_go_live_at = obj.go_live_at
            save!(rev; update_fields = [:approved_go_live_at])
            update!(exclude(page_revisions(obj); id = rev.id); approved_go_live_at = nothing)
            if obj.live_revision_id !== nothing                   # (live already: it stays as it is until then)
                log_action === false || log_schedule!(obj, rev, user, changed)
                return obj
            end
            obj.live = false
        else
            obj.live = true
            obj.has_unpublished_changes = !is_latest_revision(rev)
            update!(page_revisions(obj); approved_go_live_at = nothing)
        end
        obj.expired = false
        if obj.live
            obj.last_published_at = now_
            obj.live_revision = rev
            obj.first_published_at === nothing && (obj.first_published_at = now_)
            old_title = title_before_publish(obj, rev, previous_revision)
        else
            obj.live_revision = nothing
        end
        save_page!(obj)
        send(page_published, typeof(obj); instance = obj, revision = rev)
        obj.live && send(published, typeof(obj); instance = obj, revision = rev)
        obj.live && update_aliases!(obj; revision = rev, content = rev.content)      # (aliases.jl)
        after_publish_workflow!(obj, user)                                            # (workflows.jl)
        if log_action !== false && log_action !== nothing       # (audit_log.jl)
            obj.live ? log_publish!(obj, rev, user, changed, log_action, previous_revision, old_title) :
                       obj.go_live_at !== nothing && log_schedule!(obj, rev, user, changed)
        end
        obj
    end
end

"`publish!(page)`: save the page's (or other draft-state object's) current values as a revision and publish it."
publish!(@nospecialize(page::Model); user = nothing, kw...) =
    publish!(save_revision!(is_page(page) ? specific(page) : page; user = user); user = user, kw...)

"""
    unpublish!(page; set_expired = false, include_descendants = false, user = nothing)

Take the page off the site (Wagtail's `unpublish`): not live, no live revision, its content kept as a draft.
`set_expired` marks it expired (as `publish_scheduled` does at `expire_at`). Sends `page_unpublished`.
"""
function unpublish!(@nospecialize(page::Model); set_expired::Bool = false, commit::Bool = true, user = nothing,
                    log_action = true, include_descendants::Bool = false)
    is_page(page) || return unpublish_object!(page; set_expired, commit, user, log_action)
    p = specific(page)
    atomic() do
        if p.live === true
            p.live = false
            p.has_unpublished_changes = true
            p.live_revision = nothing
            set_expired && (p.expired = true)
            if commit
                save_page!(p; clean = false)
                update!(page_revisions(p); approved_go_live_at = nothing)
                send(page_unpublished, typeof(p); instance = p)
                send(unpublished, typeof(p); instance = p)
            end
            (log_action === false || log_action === nothing) ||
                JuangoCMS.log_action(p, log_action isa AbstractString ? log_action : "wagtail.unpublish"; user = user)
            # (and its aliases, which follow it, without entries of their own: Wagtail's UnpublishPageAction)
            for a in specific(filter(objects(Page); alias_of_id = p.id))
                unpublish!(a; user = user, log_action = false)
            end
        end
        if include_descendants
            for d in specific(live(get_descendants(p)))
                unpublish!(d; user = user)
            end
        end
    end
    page !== p && (page.live = p.live; page.has_unpublished_changes = p.has_unpublished_changes; page.live_revision_id = p.live_revision_id;
                   page.expired = p.expired)
    p
end
"`unpublish!(qs)`: unpublish every page of a queryset (Wagtail's `PageQuerySet.unpublish`)."
unpublish!(@nospecialize(qs::QuerySet)) = (foreach(p -> unpublish!(p), specific(qs)); nothing)

"`scheduled_revision(page)`: the revision (of a page or another draft-state object) waiting for its `approved_go_live_at`, or nothing."
scheduled_revision(@nospecialize(page)) =
    first(filter(is_page(page) ? page_revisions(page) : order_by(object_revisions(page), "-created_at", "-id"); approved_go_live_at__isnull = false))
"`approved_schedule(page)`: a revision of the page is scheduled to go live (what `annotate_approved_schedule!` found, if it ran)."
approved_schedule(@nospecialize(page)) = get(() -> scheduled_revision(page) !== nothing, instance_cache(page), :_cms_approved_schedule)::Bool

"""
    annotate_approved_schedule!(pages) -> pages

Find which of the pages have a revision scheduled to go live, in one query, so `approved_schedule` (and `status_string`)
needs none for them (Wagtail's `PageQuerySet.annotate_approved_schedule`).
"""
function annotate_approved_schedule!(pages)
    ps = Any[p for p in pages if p.id !== nothing]
    isempty(ps) && return pages
    ids = String[string(p.id) for p in ps]
    scheduled = Set{String}(string(x) for x in values_list(filter(objects(Revision); base_content_type = get_for_model(Page), object_id__in = ids,
                                                                  approved_go_live_at__isnull = false), :object_id; flat = true))
    for p in ps
        instance_cache(p)[:_cms_approved_schedule] = string(p.id) in scheduled
    end
    pages
end

"`status_string(page)`: \"live\", \"draft\", \"live + draft\", \"scheduled\", \"live + scheduled\", \"expired\", \"in moderation\" or \"live + in moderation\" (Wagtail's)."
function status_string(@nospecialize(page))
    if page.live !== true
        page.expired === true ? "expired" : approved_schedule(page) ? "scheduled" : in_moderation(page) ? "in moderation" : "draft"
    else
        approved_schedule(page) ? "live + scheduled" : in_moderation(page) ? "live + in moderation" :
            page.has_unpublished_changes === true ? "live + draft" : "live"
    end
end
in_moderation(@nospecialize(obj)) =
    uses_workflows(typeof(obj)) && get(() -> workflow_in_progress(obj), instance_cache(obj), :_cms_in_moderation)::Bool  # (workflows.jl)

"""
    prefetch_workflow_states!(pages) -> pages

Find which of the pages have a workflow in progress, in one query, so `in_moderation` (and `status_string`) needs none
for them (Wagtail's `PageQuerySet.prefetch_workflow_states`).
"""
function prefetch_workflow_states!(pages)
    ps = Any[p for p in pages if p.id !== nothing]
    isempty(ps) && return pages
    if !workflows_enabled()
        foreach(p -> instance_cache(p)[:_cms_in_moderation] = false, ps)
        return pages
    end
    moderated = Set{String}(string(x) for x in values_list(filter(objects(WorkflowState); base_content_type_id = get_for_model(Page).id,
                                                                   object_id__in = String[string(p.id) for p in ps], status = WF_IN_PROGRESS),
                                                            :object_id; flat = true))
    for p in ps
        instance_cache(p)[:_cms_in_moderation] = string(p.id) in moderated
    end
    pages
end

"""
    publish_scheduled(; dryrun = false, io = stdout) -> (unpublished, published)

What `manage.jl publish_scheduled` does (Wagtail's command; run it every few minutes from cron): unpublish live
pages whose `expire_at` has passed (marked expired), then publish the revisions whose `approved_go_live_at` has
come (one whose own `expire_at` has passed is dropped instead).
"""
function publish_scheduled(; dryrun::Bool = false, io::IO = stdout)
    now_ = timezone_now()
    expired = collect(Any, order_by(filter(objects(Page); live = true, expire_at__lt = now_), "expire_at"))
    # (and the other draft-state models' expired objects, as Wagtail's)
    for T in draftstate_models_in_use()
        append!(expired, collect(order_by(filter(objects(T); live = true, expire_at__lt = now_), "expire_at")))
    end
    revs = collect(order_by(filter(objects(Revision); approved_go_live_at__lt = now_), "approved_go_live_at"))
    if dryrun
        println(io, "Will do a dry run.")
        println(io, isempty(expired) ? "No objects to be unpublished." : "Expired objects to be unpublished:")
        for p in expired
            if is_page(p)
                println(io, Dates.format(p.expire_at, "yyyy-mm-dd HH:MM"), "\t", nameof(specific_class(p)), "\t", p.slug, "\t", p.title)
            else
                println(io, Dates.format(p.expire_at, "yyyy-mm-dd HH:MM"), "\t", modelmeta(typeof(p)).verbose_name, "\t", string(p))
            end
        end
        println(io, isempty(revs) ? "No objects to go live." : "Revisions to be published:")
        for r in revs
            println(io, Dates.format(r.approved_go_live_at, "yyyy-mm-dd HH:MM"), "\t", r.object_str)
        end
        return (length(expired), length(revs))
    end
    for p in expired
        unpublish!(p; set_expired = true, log_action = "wagtail.unpublish.scheduled")
    end
    published = 0
    for r in revs
        exp = get(r.content, "expire_at", nothing)
        if exp !== nothing && exp != "" && parse_cms_datetime(exp) < now_
            r.approved_go_live_at = nothing
            save!(r; update_fields = [:approved_go_live_at])
        else
            publish!(r; log_action = "wagtail.publish.scheduled")
            published += 1
        end
    end
    (length(expired), published)
end

parse_cms_datetime(s) = s isa DateTime ? s : DateTime(replace(first(String(s), 23), r"Z$" => ""), dateformat"yyyy-mm-ddTHH:MM:SS.s")

# --- locking (Wagtail's LockableMixin) --------------------------------------------------------------------------

"`lock_page!(page, user)`: lock the page (or another lockable object) for editing by others (Wagtail's lock)."
function lock_page!(@nospecialize(page::Model), user = nothing)
    page.locked = true; page.locked_by = user; page.locked_at = timezone_now()
    save_lock_fields!(page)
    page
end
"`unlock_page!(page)`: unlock a page or another lockable object."
function unlock_page!(@nospecialize(page::Model))
    page.locked = false; page.locked_by = nothing; page.locked_at = nothing
    save_lock_fields!(page)
    page
end
save_lock_fields!(@nospecialize(obj::Model)) =
    is_page(obj) ? save_page!(obj; clean = false, update_fields = [:locked, :locked_by, :locked_at]) :
                   save!(obj; update_fields = [:locked, :locked_by, :locked_at])

# --- purging old revisions (Wagtail's purge_revisions command) ----------------------------------------------------------

"""
    purge_revisions(; days = nothing, pages = true, non_pages = true) -> (deleted, protected)

Delete the revisions that aren't their object's latest, nor scheduled to be published (`approved_go_live_at`), nor in a
workflow in progress or needing changes (when WAGTAIL_WORKFLOW_ENABLED); with `days`, only those older than that many
days. `pages` and `non_pages`: only pages' revisions, or only other models' (both or neither: all). A revision a
protected foreign key refers to stays. Returns the number deleted and the number kept because of such references.
The `purge_revisions` command (`--days`, `--pages`, `--non-pages`) runs it.
"""
function purge_revisions(; days = nothing, pages::Bool = true, non_pages::Bool = true)
    qs = objects(Revision)
    if pages != non_pages
        page_ct = get_for_model(Page)
        qs = pages ? filter(qs; base_content_type_id = page_ct.id) : exclude(qs; base_content_type_id = page_ct.id)
    end
    qs = filter(qs; approved_go_live_at__isnull = true)
    if workflows_enabled()
        busy = collect(values_list(filter(objects(TaskState); workflow_state__status__in = [WF_IN_PROGRESS, WF_NEEDS_CHANGES]), :revision_id; flat = true))
        isempty(busy) || (qs = exclude(qs; id__in = busy))
    end
    days === nothing || days == 0 || (qs = filter(qs; created_at__lt = timezone_now() - Dates.Day(days)))
    deleted = protected = 0
    for rev in collect(order_by(qs, "id"))
        is_latest_revision(rev) && continue
        try
            Juango.delete!(rev)
            deleted += 1
        catch e
            e isa Juango.ProtectedError || rethrow()
            protected += 1
        end
    end
    deleted, protected
end

function register_revision_commands!()
    Juango.register_command!("purge_revisions";
                             help = "Delete revisions which are not the latest revision, published or scheduled to be published, or in moderation",
                             arguments = [Juango.arg("--days"; type = Int, help = "Only delete revisions older than this number of days"),
                                          Juango.arg("--pages"; action = :store_true, help = "Only delete revisions of page models"),
                                          Juango.arg("--non-pages"; action = :store_true, help = "Only delete revisions of non-page models")]) do opts
        deleted, protected = purge_revisions(; days = opts.days, pages = opts.pages, non_pages = opts.non_pages)
        io = Juango.cmd_stdout()
        if deleted > 0
            println(io, "Successfully deleted $deleted revisions")
            println(io, "Ignored $protected revisions because one or more protected relations exist that prevent deletion.")
        else
            println(io, "No revisions deleted")
        end
    end
    nothing
end

# --- signals (Wagtail's wagtail.signals) ------------------------------------------------------------------------

"Sent after a page is published (or scheduled): `instance` (the page as its own type) and `revision`."
const page_published = Signal("page_published")
"Sent after a page is unpublished: `instance`."
const page_unpublished = Signal("page_unpublished")
"Sent after a page's slug changes (its `url_path` and its descendants' have changed): `instance`, and `instance_before` (the page as it was in the database, as its own type)."
const page_slug_changed = Signal("page_slug_changed")
"Sent before `move_page!` moves the page (Wagtail's pre_page_move): `instance`, `parent_page_before`, `parent_page_after`, `url_path_before`, `url_path_after`."
const pre_page_move = Signal("pre_page_move")
"Sent after `move_page!` (Wagtail's post_page_move): `instance`, `parent_page_before`, `parent_page_after`, `url_path_before`, `url_path_after`, `instance_before` (the page before the move, as its own type)."
const page_moved = Signal("page_moved")
"Sent after `copy_page!`: `instance` (the copy) and `source`."
const page_copied = Signal("page_copied")
