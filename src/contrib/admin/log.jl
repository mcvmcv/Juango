# Admin change history ---------------------------------------------------------------------------------
#
# Every add, change and delete made in the admin is recorded as a LogEntry. Record your own
# with `log_action!(user, obj, CHANGE, "Published.")`.

@model struct LogEntry
    action_time = DateTimeField(auto_now_add = true)
    user = ForeignKey(USER_MODEL, null = true, on_delete = :SET_NULL)
    content_type = ForeignKey(ContentType, null = true, on_delete = :SET_NULL)
    object_id = TextField(null = true, blank = true)
    object_repr = CharField(max_length = 200)
    action_flag = IntegerField()
    change_message = TextField(blank = true)
    Meta(table = "juango_admin_log", app_label = "admin", ordering = ["-action_time", "-id"],
         verbose_name = "log entry", verbose_name_plural = "log entries")
end

# LogEntry action flags.
const ADDITION, CHANGE, DELETION = 1, 2, 3

"""
    log_action!(user, obj, flag, message = "")

Record an admin action on `obj` by `user` (`ADDITION`, `CHANGE` or `DELETION`). The message is text, or a change
message as Django's admin builds it: a list of `Dict("added" => ...)`, `Dict("changed" => Dict("fields" => [...]))` and
`Dict("deleted" => ...)` (see `construct_change_message`), stored as JSON and translated when shown
(`get_change_message`). Without one: `[{"added": {}}]` for an addition, `[]` ("No fields changed.") for a change.
A proxy model's objects are logged under the proxy's own content type, as Django's admin does
(`get_for_model(obj; for_concrete_model = false)`).
"""
Base.@nospecializeinfer function log_action!(user, @nospecialize(obj::Model), flag::Integer, message = "")
    u = user isa Juango.AbstractBaseUser ? user : nothing
    msg = message isa AbstractVector ? JSON.json(message) :
          isempty(message) ? (flag == ADDITION ? "[{\"added\": {}}]" : flag == CHANGE ? "[]" : "") : String(message)
    create(LogEntry; user = u, content_type = get_for_model(obj; for_concrete_model = false), object_id = pk_string(obj),
           object_repr = first(string(obj), 200), action_flag = flag, change_message = msg)
end

"""
    get_change_message(entry::LogEntry) -> String

The entry's change message, translated (Django's `LogEntry.get_change_message`): a JSON one ("Changed Title and
History. Added article “Intro”.") in the active language; text as it was written.
"""
function get_change_message(e::LogEntry)
    cm = something(e.change_message, "")
    (isempty(cm) || cm[1] != '[') && return cm
    data = try JSON.parse(cm) catch; return cm end
    data isa AbstractVector || return cm
    fmt(t, d) = replace(t, r"\{(\w+)\}" => m -> string(get(d, m[2:end-1], m)))
    messages = String[]
    for sub in data
        sub isa AbstractDict || continue
        if haskey(sub, "added")
            a = sub["added"]
            if a isa AbstractDict && !isempty(a)
                push!(messages, fmt(gettext("Added {name} “{object}”."), Dict("name" => gettext(string(get(a, "name", ""))), "object" => string(get(a, "object", "")))))
            else
                push!(messages, gettext("Added."))
            end
        elseif haskey(sub, "changed")
            c = sub["changed"]
            fields = get_text_list([gettext(string(f)) for f in get(c, "fields", Any[])], gettext("and"))
            if haskey(c, "name")
                push!(messages, fmt(gettext("Changed {fields} for {name} “{object}”."),
                                    Dict("fields" => fields, "name" => gettext(string(c["name"])), "object" => string(get(c, "object", "")))))
            else
                push!(messages, fmt(gettext("Changed {fields}."), Dict("fields" => fields)))
            end
        elseif haskey(sub, "deleted")
            d = sub["deleted"]
            push!(messages, fmt(gettext("Deleted {name} “{object}”."), Dict("name" => gettext(string(get(d, "name", ""))), "object" => string(get(d, "object", "")))))
        end
    end
    out = join((isempty(m) ? m : uppercasefirst(m) for m in messages), " ")
    isempty(out) ? gettext("No fields changed.") : out
end

"The object the entry is about (Django's `LogEntry.get_edited_object`); an error when it no longer exists."
function get_edited_object(e::LogEntry)
    T = e.content_type === nothing ? nothing : model_class(e.content_type)
    T === nothing && throw(DoesNotExist("The log entry's model no longer exists."))
    get(base_objects(T); pk = e.object_id)
end

"""
The admin URL of the entry's object (Django's `LogEntry.get_admin_url`): its change page through the per-model URL
name `admin:<app>_<model>_change`, or `nothing` when that doesn't resolve (a model no longer in the admin).
"""
function get_admin_url(e::LogEntry)
    (e.content_type === nothing || e.object_id === nothing) && return nothing
    T = model_class(e.content_type)
    T === nothing && return nothing
    m = modelmeta(T)
    try
        reverse_url("admin:" * m.app * "_" * model_name(T) * "_change", Admin.admin_quote(e.object_id))
    catch err
        err isa NoReverseMatch || rethrow()
        nothing
    end
end

Base.show(io::IO, e::LogEntry) = print(io, e.action_flag == ADDITION ? "Added" : e.action_flag == DELETION ? "Deleted" : "Changed",
                                      " “", e.object_repr, "”")
tattr(e::LogEntry, ::Val{:is_addition}) = e.action_flag == ADDITION
tattr(e::LogEntry, ::Val{:is_change}) = e.action_flag == CHANGE
tattr(e::LogEntry, ::Val{:is_deletion}) = e.action_flag == DELETION
tattr(e::LogEntry, ::Val{:get_change_message}) = get_change_message(e)
tattr(e::LogEntry, ::Val{:get_admin_url}) = get_admin_url(e)
tattr(e::LogEntry, ::Val{:get_edited_object}) = get_edited_object(e)
