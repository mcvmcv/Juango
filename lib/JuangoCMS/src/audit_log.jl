# --- the audit log (Wagtail's wagtail.models.audit_log, wagtail.log_actions and register_core_log_actions) -----------
#
#     log_action(page, "wagtail.publish"; user = editor, revision = rev)   # a PageLogEntry; a ModelLogEntry for other models
#     get_logs_for_instance(page)                                           # its entries, the latest first
#     with_log_context(; user = editor) do ctx ... end                      # entries made inside share ctx.uuid and the user
#     register_hook!("register_log_actions") do reg
#         register_log_action!(reg, "myapp.export", "Export", "Exported")   # or a message function of the entry
#     end
#
# Every action of the editor on a page or another object is logged (create, edit, publish, unpublish, revert, lock, move,
# copy, delete, ...), each entry with its action, the user, a label (the object's title then), the revision, `data`
# (JSON) and a uuid shared by the entries of one request. Entries stay when their object is deleted (`deleted` marks the
# deletion's own entry). Pages' entries are PageLogEntry, every other model's ModelLogEntry (`log_model_for_model(T)`).

"What every log entry has (Wagtail's BaseLogEntry)."
@abstract_model struct BaseLogEntry
    content_type = ForeignKey(ContentType; null = true, blank = true, on_delete = :SET_NULL, related_name = Symbol("+"),
                              verbose_name = "content type")
    label = TextField()
    action = CharField(max_length = 255, blank = true, db_index = true)
    data = JSONField(blank = true, default = Dict)
    timestamp = DateTimeField(db_index = true, verbose_name = "timestamp (UTC)")
    uuid = UUIDField(null = true, blank = true, editable = false,
                     help_text = "Log entries that happened as part of the same user action are assigned the same UUID")
    user = ForeignKey(:__user_model__; null = true, blank = true, on_delete = :DO_NOTHING, db_constraint = false,
                      related_name = Symbol("+"))
    revision = ForeignKey(Revision; null = true, blank = true, on_delete = :DO_NOTHING, db_constraint = false,
                          related_name = Symbol("+"))
    content_changed = BooleanField(default = false, db_index = true)
    deleted = BooleanField(default = false)
end

"A log entry of any model but a page (Wagtail's ModelLogEntry): its object's content type and key."
@model struct ModelLogEntry <: BaseLogEntry
    object_id = CharField(max_length = 255, db_index = true)
    Meta(table = "cms_modellogentry", app_label = "cms", verbose_name = "model log entry", verbose_name_plural = "model log entries",
         ordering = ["-timestamp", "-id"], indexes = [Index(fields = ["uuid", "action", "timestamp"], name = "cms_modellogentry_uuid_idx")])
end

"A page's log entry (Wagtail's PageLogEntry): the page stays a key after it's deleted."
@model struct PageLogEntry <: BaseLogEntry
    page = ForeignKey(Page; on_delete = :DO_NOTHING, db_constraint = false, related_name = Symbol("+"))
    Meta(table = "cms_pagelogentry", app_label = "cms", verbose_name = "page log entry", verbose_name_plural = "page log entries",
         ordering = ["-timestamp", "-id"], indexes = [Index(fields = ["uuid", "action", "timestamp"], name = "cms_pagelogentry_uuid_idx")])
end

Base.show(io::IO, e::ModelLogEntry) =
    print(io, "ModelLogEntry ", e.id, ": '", e.action, "' on '", log_entry_object_verbose_name(e), "' with id ", e.object_id)
Base.show(io::IO, e::PageLogEntry) =
    print(io, "PageLogEntry ", e.id, ": '", e.action, "' on '", log_entry_object_verbose_name(e), "' with id ", e.page_id)

"The key of the object a log entry is about (a page's id, or another object's key as text)."
log_entry_object_id(e::PageLogEntry) = e.page_id
"An entry's page (Wagtail's `log_entry.page`): the one a listing put in its cache (`:_cms_page`), else from the database."
log_entry_page(e::PageLogEntry) = get!(() -> first(filter(objects(Page); id = e.page_id)), instance_cache(e), :_cms_page)
log_entry_object_id(e::ModelLogEntry) = e.object_id

# --- the registry of actions and log models (Wagtail's LogActionRegistry) --------------------------------------------

"How an action's entries read (Wagtail's LogFormatter): its label, and its message and comment (text, or a function of the entry)."
struct LogFormatter
    label::String
    message::Any
    comment::Any
end
LogFormatter(label, message) = LogFormatter(string(label), message, "")

"""
    LogActionRegistry()

The log actions and which log model each model's entries go to (Wagtail's LogActionRegistry). The functions of the
`register_log_actions` hook fill it the first time it's asked (`(reg) -> register_log_action!(reg, ...)`).
"""
mutable struct LogActionRegistry
    has_scanned_for_actions::Bool
    formatters::Dict{String,LogFormatter}
    choices::Vector{Tuple{String,String}}
    models::Vector{Pair{Any,Any}}            # a model (its multi-table children and Julia subtypes too) => its log model
end
LogActionRegistry() = LogActionRegistry(false, Dict{String,LogFormatter}(), Tuple{String,String}[], Pair{Any,Any}[])

"The registry the editor logs with (Wagtail's `wagtail.log_actions.registry`)."
const LOG_REGISTRY = LogActionRegistry()

function scan_for_actions!(reg::LogActionRegistry)
    reg.has_scanned_for_actions && return reg
    reg.has_scanned_for_actions = true
    for f in get_hooks("register_log_actions")
        f(reg)
    end
    reg
end
"`register_log_action!(reg, action, label, message; comment = \"\")`: an action, its label (in filters) and its message (text, or `entry -> text`)."
function register_log_action!(reg::LogActionRegistry, action::AbstractString, label, message; comment = "")
    haskey(reg.formatters, action) || push!(reg.choices, (String(action), string(label)))
    reg.formatters[String(action)] = LogFormatter(string(label), message, comment)
    reg
end
"`register_log_model!(reg, T, LogModel)`: `T`'s entries (and its children's) are `LogModel`s (Wagtail's `register_model`)."
function register_log_model!(reg::LogActionRegistry, @nospecialize(T), @nospecialize(L))
    filter!(p -> p.first !== T, reg.models)
    push!(reg.models, T => L)
    reg
end
"`log_action_choices(reg)`: `(action, label)` of every registered action (Wagtail's `get_choices`)."
log_action_choices(reg::LogActionRegistry = LOG_REGISTRY) = scan_for_actions!(reg).choices
"`log_action_exists(reg, action)`: the action is registered."
log_action_exists(reg::LogActionRegistry, action) = haskey(scan_for_actions!(reg).formatters, string(action))
log_action_exists(action) = log_action_exists(LOG_REGISTRY, action)
"`log_action_label(reg, action)`: an action's label."
log_action_label(reg::LogActionRegistry, action) = scan_for_actions!(reg).formatters[string(action)].label
log_action_label(action) = log_action_label(LOG_REGISTRY, action)
"`log_formatter(reg, entry)`: the formatter of an entry's action, or nothing."
log_formatter(reg::LogActionRegistry, @nospecialize(e)) = get(scan_for_actions!(reg).formatters, string(e.action), nothing)
"`format_log_message(f, entry)`, `format_log_comment(f, entry)`: a formatter's text for an entry."
format_log_message(f::LogFormatter, @nospecialize(e)) = string(f.message isa AbstractString ? f.message : f.message(e))
format_log_comment(f::LogFormatter, @nospecialize(e)) = string(f.comment isa AbstractString ? f.comment : f.comment(e))
"`log_entry_models(reg)`: the distinct log models."
log_entry_models(reg::LogActionRegistry = LOG_REGISTRY) = unique(Any[p.second for p in scan_for_actions!(reg).models])

matches_log_type(@nospecialize(T), @nospecialize(A)) =
    A === Model ? T <: Model : (A === Page ? is_page_model(T) : (T <: A || any(L -> L === A, Juango.lineage(T))))
"`log_model_for_model(T)`: the log model of `T`'s entries (the most recently registered match), or nothing."
function log_model_for_model(reg::LogActionRegistry, @nospecialize(T))
    scan_for_actions!(reg)
    best = nothing
    for (A, L) in reg.models
        matches_log_type(T, A) || continue
        # (the most specific match: Page's over Model's)
        (best === nothing || best[1] === Model) && (best = (A, L))
    end
    best === nothing ? nothing : best[2]
end
log_model_for_model(@nospecialize(T)) = log_model_for_model(LOG_REGISTRY, T)

# --- the log context: the request's user and one uuid for its entries (Wagtail's LogContext) ------------------------

"The user and uuid of the entries logged inside it (Wagtail's LogContext)."
struct LogContext
    user::Any
    uuid::Union{Nothing,Juango.UUID}
end
LogContext(; user = nothing, generate_uuid::Bool = true) = LogContext(user, generate_uuid ? uuid4() : nothing)
const EMPTY_LOG_CONTEXT = LogContext(nothing, nothing)
const LOG_CONTEXT = Base.ScopedValues.ScopedValue{LogContext}(EMPTY_LOG_CONTEXT)
"`active_log_context()`: the log context in force (an empty one outside any)."
active_log_context() = LOG_CONTEXT[]
"""
    with_log_context(f; user = nothing, generate_uuid = true)
    with_log_context(f, ctx::LogContext)

Run `f(ctx)` with a log context (Wagtail's `with LogContext(user=...)`): entries logged inside without a user or uuid
of their own get the context's. The editor's views run in one with the request's user.
"""
with_log_context(f, ctx::LogContext) = Base.ScopedValues.with(() -> f(ctx), LOG_CONTEXT => ctx)
with_log_context(f; user = nothing, generate_uuid::Bool = true) = with_log_context(f, LogContext(; user, generate_uuid))

# --- logging -----------------------------------------------------------------------------------------------------------

"A saved user, or nothing (an anonymous user isn't logged)."
log_user(u) = u === nothing || !(u isa Model) || getproperty(u, :pk) === nothing ? nothing : u

"An object's title as its entries keep it (Wagtail's `get_instance_title`): a page's admin title, else its text."
function log_instance_title(@nospecialize(obj))
    is_page(obj) && return admin_display_title(obj)
    s = string(obj)
    isempty(s) ? string(nameof(typeof(obj)), " object (", obj.pk, ")") : s
end

"""
    log_entry!(LogModel, instance, action; user, uuid, title, data, revision, content_changed, deleted, timestamp) -> entry

Write a log entry of `instance` (Wagtail's `LogEntry.objects.log_action`), without the context: `log_action` is the
usual way. The action must be registered (a ValidationError otherwise).
"""
function log_entry!(@nospecialize(L), @nospecialize(instance), action::AbstractString; user = nothing, uuid = nothing, title = nothing,
                    data = nothing, revision = nothing, content_changed::Bool = false, deleted::Bool = false, timestamp = nothing)
    instance.pk === nothing && throw(ArgumentError("Attempted to log an action for object $(repr(instance)) with empty primary key"))
    log_action_exists(action) || throw(ValidationError(Dict(:action => [fmt("The log action '%(action_name)s' has not been registered.", (; action_name = action))])))
    t = title === nothing || isempty(string(title)) ? log_instance_title(instance) : string(title)
    kw = Dict{Symbol,Any}(:content_type_id => get_for_model(typeof(instance); for_concrete_model = false).id, :label => t,
                          :action => String(action), :timestamp => something(timestamp, timezone_now()),
                          :data => data === nothing ? Dict{String,Any}() : data, :uuid => uuid,
                          :user_id => (u = log_user(user); u === nothing ? nothing : u.pk),
                          :revision_id => revision === nothing ? nothing : revision isa Model ? revision.id : revision,
                          :content_changed => content_changed, :deleted => deleted)
    if L === PageLogEntry
        kw[:page_id] = instance.id
    else
        kw[:object_id] = Juango.pk_string(instance)
    end
    create(L; kw...)
end

"""
    log_action(instance, action; user, uuid, revision, data, title, content_changed = false, deleted = false, timestamp) -> entry

Log an action on an object (Wagtail's `wagtail.log_actions.log`): a PageLogEntry for a page, a ModelLogEntry for any
other model (or nothing for a model without a log model). The user and uuid default to the log context's.
"""
function log_action(@nospecialize(instance), action::AbstractString; user = nothing, uuid = nothing, kw...)
    L = log_model_for_model(typeof(instance))
    L === nothing && return nothing
    ctx = active_log_context()
    log_entry!(L, instance, action; user = something(log_user(user), Some(log_user(ctx.user))), uuid = something(uuid, Some(ctx.uuid)), kw...)
end

# --- querying entries (Wagtail's LogEntryQuerySet and the managers) ----------------------------------------------------

"`log_entries_for_instance(L, obj)`: the entries of an object (Wagtail's `for_instance`)."
log_entries_for_instance(::Type{PageLogEntry}, @nospecialize(obj)) = filter(objects(PageLogEntry); page_id = obj.id)
log_entries_for_instance(::Type{ModelLogEntry}, @nospecialize(obj)) =
    filter(objects(ModelLogEntry); content_type_id = get_for_model(typeof(obj); for_concrete_model = false).id, object_id = Juango.pk_string(obj))
"`get_logs_for_instance(obj)`: an object's entries, the latest first (Wagtail's `registry.get_logs_for_instance`)."
function get_logs_for_instance(@nospecialize(obj))
    L = log_model_for_model(typeof(obj))
    L === nothing ? Juango.none(objects(ModelLogEntry)) : log_entries_for_instance(L, obj)
end
"`log_entries_for_model(L, T)`: the entries of a model's objects (Wagtail's `get_for_model`; a page type's by content type)."
log_entries_for_model(@nospecialize(L), @nospecialize(T)) =
    T isa Type && T <: Model ? filter(objects(L); content_type_id = get_for_model(T).id) : Juango.none(objects(L))
"`log_entries_for_user(L, user)`: the entries a user made."
log_entries_for_user(@nospecialize(L), user) = filter(objects(L); user_id = user isa Model ? user.pk : user)

"`log_entry_actions(qs)`: the actions of a queryset's entries."
log_entry_actions(qs) = Set{String}(values_list(order_by(qs), :action; flat = true))
"`log_entry_user_ids(qs)`: the users who made a queryset's entries."
log_entry_user_ids(qs) = Set{Any}(values_list(order_by(qs), :user_id; flat = true))
"`log_entry_users(qs)`: those users, by username."
log_entry_users(qs) = order_by(filter(user_queryset(); pk__in = collect(filter(!isnothing, log_entry_user_ids(qs)))), Juango.username_field(Juango.get_user_model()))
"`log_entry_content_type_ids(qs)`: the content types of a queryset's entries (a page's are Page's)."
log_entry_content_type_ids(qs) = Juango.model_of(qs) === PageLogEntry ? (exists(qs) ? Set{Any}([get_for_model(Page).id]) : Set{Any}()) :
                                                                         Set{Any}(values_list(order_by(qs), :content_type_id; flat = true))
"`filter_log_entries_on_content_type(qs, ct)`: the entries of a content type (pages' are all Page's)."
filter_log_entries_on_content_type(qs, ct) =
    Juango.model_of(qs) === PageLogEntry ? (ct.id == get_for_model(Page).id ? qs : Juango.none(qs)) : filter(qs; content_type_id = ct.id)

"""
    log_entries_with_instances(qs) -> [(entry, object or nothing)]

Each entry with its object, if it still exists (Wagtail's `with_instances`): one query per content type.
"""
function log_entries_with_instances(qs)
    entries = collect(qs)
    byct = Dict{Any,Vector{Any}}()
    for e in entries
        push!(get!(byct, e.content_type_id, Any[]), log_entry_object_id(e))
    end
    found = Dict{Any,Any}()
    for (ctid, ids) in byct
        ct = ctid === nothing ? nothing : first(filter(objects(ContentType); id = ctid))
        T = ct === nothing ? nothing : model_class(ct)
        T === nothing && continue
        keys_ = Any[k for k in (Juango.parse_pk(T, string(i)) for i in ids) if k !== nothing]
        isempty(keys_) && continue
        for o in filter(objects(T); pk__in = keys_)
            found[(ctid, Juango.pk_string(o))] = o
        end
    end
    Any[(e, get(found, (e.content_type_id, string(log_entry_object_id(e))), nothing)) for e in entries]
end

"The uuid of a user's latest entry of an action on a revision (Wagtail's `latest_uuid_for_user_revision_action`), or nothing."
function latest_uuid_for_user_revision_action(qs, user, revision, action)
    u = log_user(user)
    first(values_list(order_by(filter(qs; user_id = u === nothing ? nothing : u.pk, revision_id = revision.id, action = action,
                                      uuid__isnull = false), "-timestamp"), :uuid; flat = true))
end

"""
    latest_by_uuid_and_action(qs) -> QuerySet

The entries without a uuid, and the latest of each uuid and action (Wagtail's `latest_by_uuid_and_action`): the
history shows a request's edits once.
"""
function latest_by_uuid_and_action(qs)
    L = Juango.model_of(qs)
    latest = Dict{Tuple{Any,String},Tuple{Any,Any}}()
    for (id, u, a, t) in values_list(filter(order_by(objects(L)), Q(uuid__isnull = false) & Q(id__in = values_list(order_by(qs), :id; flat = true))),
                                     :id, :uuid, :action, :timestamp)
        k = (u, a)
        cur = get(latest, k, nothing)
        (cur === nothing || (t, id) > cur) && (latest[k] = (t, id))
    end
    ids = Any[v[2] for v in values(latest)]
    isempty(ids) ? filter(qs; uuid__isnull = true) : filter(qs, Q(uuid__isnull = true) | Q(id__in = ids))
end

"""
    log_entries_viewable_by_user(L, user) -> QuerySet

The entries a user may see in the site history (Wagtail's `viewable_by_user`). Pages': those of the pages they may
explore, and of deleted pages for those who may add or edit at the root (and superusers). Others': all for a superuser,
else those of the content types they have any permission of.
"""
function log_entries_viewable_by_user(::Type{PageLogEntry}, user)
    explorable = values_list(explorable_pages(user), :id; flat = true)
    q = Q(page_id__in = collect(explorable))
    root = first(filter(objects(Page); depth = 1))
    rp = root === nothing ? nothing : page_permissions(specific(root), user)
    if is_superuser(user) || (rp !== nothing && (can_add_subpage(rp) || can_edit(rp)))
        deleted_ids = collect(values_list(filter(objects(PageLogEntry); deleted = true), :page_id; flat = true))
        isempty(deleted_ids) || (q = q | Q(page_id__in = deleted_ids))
    end
    filter(objects(PageLogEntry), q)
end
function log_entries_viewable_by_user(::Type{ModelLogEntry}, user)
    is_superuser(user) && return objects(ModelLogEntry)
    used = collect(filter(!isnothing, Set{Any}(values_list(order_by(objects(ModelLogEntry)), :content_type_id; flat = true))))
    allowed = Any[]
    for ctid in used
        ct = first(filter(objects(ContentType); id = ctid))
        ct === nothing && continue
        codes = values_list(filter(objects(Juango.Permission); content_type_id = ctid), :codename; flat = true)
        any(c -> Juango.has_perm(user, ct.app_label * "." * c), codes) && push!(allowed, ctid)
    end
    filter(objects(ModelLogEntry); content_type_id__in = allowed)
end

# --- what an entry shows ------------------------------------------------------------------------------------------------

"`log_entry_message(e)`: an entry's message (Wagtail's `message`): a page's edit is \"Draft saved\"; an unknown action \"Unknown <action>\"."
function log_entry_message(@nospecialize(e); registry::LogActionRegistry = LOG_REGISTRY)
    e isa PageLogEntry && e.action == "wagtail.edit" && return gettext("Draft saved")
    f = log_formatter(registry, e)
    f === nothing ? fmt("Unknown %(action)s", (; action = e.action)) : uppercasefirst(format_log_message(f, e))
end
"`log_entry_comment(e)`: an entry's comment (a workflow action's), or \"\"."
log_entry_comment(@nospecialize(e); registry::LogActionRegistry = LOG_REGISTRY) =
    (f = log_formatter(registry, e); f === nothing ? "" : format_log_comment(f, e))
"`log_entry_user_display_name(e)`: who made it: their name, `user N (deleted)`, or \"system\"."
function log_entry_user_display_name(@nospecialize(e); users = nothing)
    e.user_id === nothing && return gettext("system")
    u = users === nothing ? first(filter(user_queryset(); pk = e.user_id)) : get(users, e.user_id, nothing)
    u === nothing && return fmt("user %(id)s (deleted)", (; id = e.user_id))
    user_display_name(u)
end
"`log_entry_object_verbose_name(e)`: the verbose name of its object's model (\"page\" for a page's)."
function log_entry_object_verbose_name(@nospecialize(e))
    e isa PageLogEntry && return string(modelmeta(Page).verbose_name)
    ct = e.content_type_id === nothing ? nothing : first(filter(objects(ContentType); id = e.content_type_id))
    ct === nothing && return string(e.content_type_id)
    T = model_class(ct)
    T === nothing ? string(e.content_type_id) : string(modelmeta(T).verbose_name)
end
Juango.tattr(e::BaseLogEntry, ::Val{:message}) = log_entry_message(e)
Juango.tattr(e::BaseLogEntry, ::Val{:comment}) = log_entry_comment(e)
Juango.tattr(e::BaseLogEntry, ::Val{:user_display_name}) = log_entry_user_display_name(e)
Juango.tattr(e::BaseLogEntry, ::Val{:object_verbose_name}) = log_entry_object_verbose_name(e)

function Juango.clean(e::BaseLogEntry)
    log_action_exists(e.action) ||
        throw(ValidationError(Dict(:action => [fmt("The log action '%(action_name)s' has not been registered.", (; action_name = e.action))])))
    nothing
end

# --- times in entries' data, and as the editor shows them -------------------------------------------------------------

"A time as entries' data keep it (Wagtail's `ensure_utc` written by DjangoJSONEncoder): ISO 8601, in UTC (`Z`) with time zones."
function log_iso_time(t)
    t === nothing && return nothing
    if t isa Juango.TimeZones.ZonedDateTime
        d = Juango.TimeZones.DateTime(Juango.TimeZones.astimezone(t, Juango.TimeZones.tz"UTC"))
        return Dates.format(d, dateformat"yyyy-mm-ddTHH:MM:SS.sss") * "Z"
    end
    t isa DateTime ? Dates.format(t, dateformat"yyyy-mm-ddTHH:MM:SS.sss") : string(t)
end
"A time in data, read back (Wagtail's `parse_datetime_localized`)."
function parse_log_time(s)
    s isa AbstractString || return s
    d = parse_cms_datetime(replace(s, r"Z$" => ""))
    endswith(s, "Z") && Juango.settings.USE_TZ ? Juango.TimeZones.ZonedDateTime(d, Juango.TimeZones.tz"UTC"; from_utc = true) : d
end
"`render_timestamp(t)`: a time as the editor shows it (Wagtail's `render_timestamp`), in local time."
function render_timestamp(t)
    t === nothing && return ""
    t isa AbstractString && (t = parse_log_time(t))
    t isa Juango.TimeZones.ZonedDateTime && (t = Juango.TimeZones.DateTime(Juango.localtime(t)))
    Dates.format(t, "d u yyyy HH:MM")
end

# --- the core actions (Wagtail's register_core_log_actions and register_workflow_log_actions) -------------------------

log_data(e, ks...) = (v = e.data; for k in ks; (v isa AbstractDict && haskey(v, k)) || return nothing; v = v[k]; end; v)
"A formatter's message from the entry's data, or `fallback` when the data lacks what it needs (Wagtail's `except KeyError`)."
log_msg(f, fallback) = e -> (r = try f(e) catch err; err isa Union{KeyError,MethodError} || rethrow(); nothing end; r === nothing ? gettext(fallback) : r)
need(x) = x === nothing ? throw(KeyError(:data)) : x

function register_core_log_actions(reg::LogActionRegistry)
    register_log_model!(reg, Model, ModelLogEntry)
    register_log_model!(reg, Page, PageLogEntry)
    a(action, label, msg; kw...) = register_log_action!(reg, action, gettext(label), msg isa AbstractString ? gettext(msg) : msg; kw...)
    a("wagtail.create", "Create", "Created")
    a("wagtail.edit", "Edit", "Edited")
    a("wagtail.delete", "Delete", "Deleted")
    a("wagtail.publish", "Publish", "Published")
    a("wagtail.publish.scheduled", "Publish scheduled draft", "Published scheduled draft")
    a("wagtail.unpublish", "Unpublish", "Unpublished")
    a("wagtail.unpublish.scheduled", "Unpublish scheduled draft", "Unpublished scheduled draft")
    a("wagtail.lock", "Lock", "Locked")
    a("wagtail.unlock", "Unlock", "Unlocked")
    a("wagtail.moderation.approve", "Approve", "Approved")
    a("wagtail.moderation.reject", "Reject", "Rejected")
    a("wagtail.rename", "Rename", log_msg(e -> fmt("Renamed from '%(old)s' to '%(new)s'",
                                                   (; old = need(log_data(e, "title", "old")), new = need(log_data(e, "title", "new")))), "Renamed"))
    a("wagtail.revert", "Revert", log_msg(e -> fmt("Reverted to previous revision with id %(revision_id)s from %(created_at)s",
                                                   (; revision_id = need(log_data(e, "revision", "id")),
                                                    created_at = render_timestamp(need(log_data(e, "revision", "created"))))), "Reverted to previous revision"))
    a("wagtail.copy", "Copy", log_msg(e -> fmt("Copied from %(title)s", (; title = need(log_data(e, "source", "title")))), "Copied"))
    a("wagtail.copy_for_translation", "Copy for translation",
      log_msg(e -> fmt("Copied for translation from %(title)s (%(locale)s)",
                       (; title = need(log_data(e, "source", "title")),
                        locale = something(get(Dict(get_content_languages()), need(log_data(e, "source_locale", "language_code")), nothing), ""))),
              "Copied for translation"))
    a("wagtail.create_alias", "Create alias",
      log_msg(e -> fmt("Created an alias of %(title)s", (; title = need(log_data(e, "source", "title")))), "Created an alias"))
    a("wagtail.convert_alias", "Convert alias into ordinary page",
      log_msg(e -> fmt("Converted the alias '%(title)s' into an ordinary page", (; title = need(log_data(e, "page", "title")))),
              "Converted an alias into an ordinary page"))
    a("wagtail.move", "Move", log_msg(e -> fmt("Moved from '%(old_parent)s' to '%(new_parent)s'",
                                               (; old_parent = need(log_data(e, "source", "title")), new_parent = need(log_data(e, "destination", "title")))), "Moved"))
    a("wagtail.reorder", "Reorder", log_msg(e -> fmt("Reordered under '%(parent)s'", (; parent = need(log_data(e, "destination", "title")))), "Reordered"))
    a("wagtail.publish.schedule", "Schedule publication", function (e)
        r = log_data(e, "revision")
        mn = log_entry_object_verbose_name(e)
        if r isa AbstractDict && haskey(r, "has_live_version") && haskey(r, "go_live_at")
            r["has_live_version"] === true ?
                fmt("Revision %(revision_id)s from %(created_at)s scheduled for publishing at %(go_live_at)s.",
                    (; revision_id = r["id"], created_at = render_timestamp(r["created"]), go_live_at = render_timestamp(r["go_live_at"]))) :
                fmt("%(model_name)s scheduled for publishing at %(go_live_at)s", (; model_name = mn, go_live_at = render_timestamp(r["go_live_at"])))
        else
            fmt("%(model_name)s scheduled for publishing", (; model_name = mn))
        end
    end)
    a("wagtail.schedule.cancel", "Unschedule publication", function (e)
        r = log_data(e, "revision")
        mn = log_entry_object_verbose_name(e)
        if r isa AbstractDict && haskey(r, "has_live_version") && haskey(r, "go_live_at")
            gl = r["go_live_at"] === nothing ? "None" : render_timestamp(r["go_live_at"])
            r["has_live_version"] === true ?
                fmt("Revision %(revision_id)s from %(created_at)s unscheduled from publishing at %(go_live_at)s.",
                    (; revision_id = r["id"], created_at = render_timestamp(r["created"]), go_live_at = gl)) :
                fmt("%(model_name)s unscheduled for publishing at %(go_live_at)s", (; model_name = mn, go_live_at = gl))
        else
            fmt("%(model_name)s unscheduled from publishing", (; model_name = mn))
        end
    end)
    a("wagtail.view_restriction.create", "Add view restrictions",
      log_msg(e -> fmt("Added the '%(restriction)s' view restriction", (; restriction = need(log_data(e, "restriction", "title")))), "Added view restriction"))
    a("wagtail.view_restriction.edit", "Update view restrictions",
      log_msg(e -> fmt("Updated the view restriction to '%(restriction)s'", (; restriction = need(log_data(e, "restriction", "title")))), "Updated view restriction"))
    a("wagtail.view_restriction.delete", "Remove view restrictions",
      log_msg(e -> fmt("Removed the '%(restriction)s' view restriction. The page is public.", (; restriction = need(log_data(e, "restriction", "title")))),
              "Removed view restriction"))
    # (comments: JuangoCMS has no comments yet, but their entries read as Wagtail's)
    comment_field(e) = (p = need(log_data(e, "comment", "contentpath")); pg = log_entry_page(e);
                        C = pg === nothing ? Page : specific_class(pg); f = Juango.findfield(modelmeta(C), Symbol(first(split(p, '.'))));
                        f === nothing ? throw(KeyError(:field)) : uppercasefirst(string(f.verbose_name)))
    for (act, label, m, fb, key) in (("wagtail.comments.create", "Add comment", "Added a comment on field %(field)s: \"%(text)s\"", "Added a comment", "comment"),
                                    ("wagtail.comments.edit", "Edit comment", "Edited a comment on field %(field)s: \"%(text)s\"", "Edited a comment", "comment"),
                                    ("wagtail.comments.delete", "Delete comment", "Deleted a comment on field %(field)s: \"%(text)s\"", "Deleted a comment", "comment"),
                                    ("wagtail.comments.resolve", "Resolve comment", "Resolved a comment on field %(field)s: \"%(text)s\"", "Resolved a comment", "comment"),
                                    ("wagtail.comments.create_reply", "Reply to comment", "Replied to comment on field %(field)s: \"%(text)s\"", "Replied to a comment", "reply"),
                                    ("wagtail.comments.edit_reply", "Edit reply to comment", "Edited a reply to a comment on field %(field)s: \"%(text)s\"", "Edited a reply", "reply"),
                                    ("wagtail.comments.delete_reply", "Delete reply to comment", "Deleted a reply to a comment on field %(field)s: \"%(text)s\"", "Deleted a reply", "reply"))
        a(act, label, log_msg(e -> fmt(m, (; field = comment_field(e), text = need(log_data(e, key, "text")))), fb))
    end
    # (workflows: their entries' comment is the reviewer's)
    wc(e) = (c = log_data(e, "comment"); c === nothing ? "" : string(c))
    a("wagtail.workflow.start", "Workflow: start",
      log_msg(e -> fmt("'%(workflow)s' started. Next step '%(task)s'", (; workflow = need(log_data(e, "workflow", "title")),
                                                                         task = need(log_data(e, "workflow", "next", "title")))), "Workflow started"); comment = wc)
    a("wagtail.workflow.approve", "Workflow: approve task", log_msg(function (e)
        nx = log_data(e, "workflow", "next")
        task = need(log_data(e, "workflow", "task", "title"))
        nx isa AbstractDict ? fmt("Approved at '%(task)s'. Next step '%(next_task)s'", (; task = task, next_task = need(get(nx, "title", nothing)))) :
                              fmt("Approved at '%(task)s'. '%(workflow)s' complete", (; task = task, workflow = need(log_data(e, "workflow", "title"))))
    end, "Workflow task approved"); comment = wc)
    a("wagtail.workflow.reject", "Workflow: reject task",
      log_msg(e -> fmt("Rejected at '%(task)s'. Changes requested", (; task = need(log_data(e, "workflow", "task", "title")))),
              "Workflow task rejected. Workflow complete"); comment = wc)
    a("wagtail.workflow.resume", "Workflow: resume task",
      log_msg(e -> fmt("Resubmitted '%(task)s'. Workflow resumed", (; task = need(log_data(e, "workflow", "task", "title")))),
              "Workflow task resubmitted. Workflow resumed"); comment = wc)
    a("wagtail.workflow.cancel", "Workflow: cancel",
      log_msg(e -> fmt("Cancelled '%(workflow)s' at '%(task)s'", (; workflow = need(log_data(e, "workflow", "title")),
                                                                  task = need(log_data(e, "workflow", "task", "title")))), "Workflow cancelled"); comment = wc)
    reg
end

# --- logging what happens to pages, objects, restrictions and revisions (Wagtail's model and action logging) ----------

"Whether the next page created logs \"wagtail.create\" (Wagtail's `save(log_action=None)` skips it)."
const LOG_PAGE_CREATE = Base.ScopedValues.ScopedValue(true)

"A new page's \"wagtail.create\" entry, by its owner (Wagtail's Page.save); a post_save receiver."
function log_page_created(sender; instance, created = false, raw = false, kw...)
    (created === true && raw !== true && LOG_PAGE_CREATE[] && is_page_model(sender)) || return nothing
    log_action(specific_or_self(instance), "wagtail.create"; user = something(log_user(active_log_context().user), Some(page_owner(instance))),
               content_changed = true)
    nothing
end
specific_or_self(@nospecialize(p)) = typeof(p) === specific_class(p) ? p : specific(p)
page_owner(@nospecialize(p)) = p.owner_id === nothing ? nothing : first(filter(user_queryset(); pk = p.owner_id))

"A view restriction saved: \"wagtail.view_restriction.create\" or \".edit\" on its page (Wagtail's PageViewRestriction.save)."
function log_view_restriction_saved(sender; instance, created = false, raw = false, kw...)
    (raw !== true && instance isa PageViewRestriction) || return nothing
    page = first(filter(objects(Page); id = instance.page_id))
    page === nothing && return nothing
    log_action(specific(page), created === true ? "wagtail.view_restriction.create" : "wagtail.view_restriction.edit";
               data = Dict{String,Any}("restriction" => Dict{String,Any}("type" => instance.restriction_type,
                                                                         "title" => restriction_title(instance.restriction_type))))
    nothing
end
"A view restriction about to be deleted: \"wagtail.view_restriction.delete\" on its page."
function log_view_restriction_deleted(sender; instance, origin = nothing, kw...)
    instance isa PageViewRestriction || return nothing
    # (only a restriction deleted itself, as Wagtail's PageViewRestriction.delete: not one going with its page, whose
    # specific row may be gone already)
    (origin === nothing || origin isa PageViewRestriction) || return nothing
    page = first(filter(objects(Page); id = instance.page_id))
    page === nothing && return nothing
    # (a page being deleted may have lost its specific row already: nothing to log against then)
    sp = try specific(page) catch e; e isa Juango.DoesNotExist || rethrow(); return nothing end
    stored = first(values_list(filter(objects(PageViewRestriction); id = instance.id), :restriction_type; flat = true))
    log_action(sp, "wagtail.view_restriction.delete";
               data = Dict{String,Any}("restriction" => Dict{String,Any}("type" => instance.restriction_type,
                                                                         "title" => restriction_title(something(stored, instance.restriction_type)))))
    nothing
end
restriction_title(t) = gettext(get(Dict(RESTRICTION_CHOICES), t, string(t)))

"A revision's schedule cancelled (`approved_go_live_at` saved empty): \"wagtail.schedule.cancel\" (Wagtail's Revision.save)."
function log_revision_unscheduled(sender; instance, update_fields = nothing, raw = false, kw...)
    (raw !== true && instance isa Revision && instance.approved_go_live_at === nothing && update_fields !== nothing &&
     any(f -> Symbol(f) === :approved_go_live_at, update_fields)) || return nothing
    obj = try revision_object(instance) catch e; e isa DoesNotExist || rethrow(); return nothing end
    log_action(obj, "wagtail.schedule.cancel"; revision = instance,
               data = Dict{String,Any}("revision" => Dict{String,Any}("id" => instance.id, "created" => log_iso_time(instance.created_at),
                                                                      "go_live_at" => log_iso_time(obj.go_live_at),
                                                                      "has_live_version" => get(instance_cache(instance), :_cms_was_live, obj.live === true))))
    nothing
end

"The data of an entry about a revision being published on a schedule (Wagtail's `log_scheduling_action`)."
log_schedule!(@nospecialize(obj), rev, user, changed) =
    log_action(obj, "wagtail.publish.schedule"; user = user, revision = rev, content_changed = changed,
               data = Dict{String,Any}("revision" => Dict{String,Any}("id" => rev.id, "created" => log_iso_time(rev.created_at),
                                                                      "go_live_at" => log_iso_time(obj.go_live_at),
                                                                      "has_live_version" => obj.live === true)))

"""
The entries of a publication (Wagtail's PublishRevisionAction): \"wagtail.rename\" when the object's text changed since
the previous revision (or the one reverted to), then \"wagtail.publish\" (or `log_action` when it's a string).
"""
function log_publish!(@nospecialize(obj), rev::Revision, user, changed, log_action_, previous_revision, old_title)
    data = nothing
    if previous_revision !== nothing
        data = Dict{String,Any}("revision" => Dict{String,Any}("id" => previous_revision.id, "created" => log_iso_time(previous_revision.created_at)))
    end
    if old_title !== nothing
        data === nothing && (data = Dict{String,Any}())
        data["title"] = Dict{String,Any}("old" => old_title, "new" => string(obj))
        log_action(obj, "wagtail.rename"; user = user, data = data, revision = rev)
    end
    log_action(obj, log_action_ isa AbstractString ? log_action_ : "wagtail.publish"; user = user, data = data, revision = rev, content_changed = changed)
end
"The object's text before this publication, when it's different (for \"wagtail.rename\"), or nothing."
function title_before_publish(@nospecialize(obj), rev::Revision, previous_revision)
    if previous_revision !== nothing
        old = string(revision_object(previous_revision))
    else
        prev = previous_revision_of(rev)
        prev === nothing && return nothing
        o = first(filter(objects(typeof(obj)); pk = obj.pk))
        old = o === nothing ? nothing : string(o)
    end
    old === nothing || old == string(obj) ? nothing : old
end
previous_revision_of(rev::Revision) = rev.id === nothing ? nothing : previous_revision(rev)

"The entry of a revision saved (Wagtail's `save_revision(log_action=...)`): an edit, or a revert to `previous_revision`."
function log_revision_saved!(@nospecialize(obj), rev::Revision, user, changed, log_action_, previous_revision, overwrite_revision)
    (log_action_ === false || log_action_ === nothing) && return nothing
    if previous_revision === nothing
        action = log_action_ isa AbstractString ? log_action_ : "wagtail.edit"
        uuid = overwrite_revision === nothing ? nothing :
               latest_uuid_for_user_revision_action(get_logs_for_instance(obj), user, overwrite_revision, action)
        log_action(obj, action; user = user, revision = rev, content_changed = changed, uuid = uuid)
    else
        log_action(obj, log_action_ isa AbstractString ? log_action_ : "wagtail.revert"; user = user, revision = rev, content_changed = changed,
                   data = Dict{String,Any}("revision" => Dict{String,Any}("id" => previous_revision.id, "created" => log_iso_time(previous_revision.created_at))))
    end
end

"`{id, title}` of a page, as entries' data have it."
page_ref(@nospecialize(p)) = p === nothing ? nothing : Dict{String,Any}("id" => p.id, "title" => admin_display_title(specific_or_self(p)))
"A locale in an entry's data (Wagtail's `{\"id\", \"language_code\"}`), by key; nothing without one."
function locale_ref(locale_id)
    locale_id === nothing && return nothing
    l = first(filter(objects(Locale); id = locale_id))
    l === nothing ? nothing : Dict{String,Any}("id" => l.id, "language_code" => l.language_code)
end

function connect_audit_log_receivers!()
    Juango.connect!(Juango.post_save, log_page_created; dispatch_uid = "cms_log_page_created")
    Juango.connect!(Juango.post_save, log_view_restriction_saved; sender = PageViewRestriction, dispatch_uid = "cms_log_view_restriction_saved")
    Juango.connect!(Juango.pre_delete, log_view_restriction_deleted; sender = PageViewRestriction, dispatch_uid = "cms_log_view_restriction_deleted")
    Juango.connect!(Juango.post_save, log_revision_unscheduled; sender = Revision, dispatch_uid = "cms_log_revision_unscheduled")
    nothing
end
