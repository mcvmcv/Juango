# --- editing sessions: who else has the editor of a page or object open (Wagtail's wagtail.admin EditingSession) ------
#
# The edit views (a page's, and a ModelViewSet's or snippet's) make a session for the user, after deleting the sessions not
# seen for an hour, and show the sessions module: a form that pings `cmsadmin:editing_sessions_ping` every
# WAGTAIL_EDITING_SESSION_PING_INTERVAL milliseconds (10000) with `is_editing` (unsaved changes) and the revision being
# edited, and releases the session (`cmsadmin:editing_sessions_release`) when the editor is left. The ping answers with the
# other users' sessions seen in the last 25 minutes (idle after 10), a newer revision someone saved, and the list's HTML.
# The script that pings (Wagtail's w-session controller) follows the form (cms/admin/includes/editing_sessions.html).

"A user's visit to an object's editor (Wagtail's EditingSession)."
@model struct EditingSession
    user = ForeignKey(:__user_model__; on_delete = :CASCADE, related_name = :cms_editing_sessions)
    content_type = ForeignKey(ContentType; on_delete = :CASCADE, related_name = Symbol("+"))
    object_id = CharField(max_length = 255)
    last_seen_at = DateTimeField()
    is_editing = BooleanField(default = false)
    Meta(table = "cms_editingsession", app_label = "cms",
         indexes = [Index(fields = ["content_type", "object_id"], name = "cms_editingsession_obj_idx")], verbose_name = "editing session")
end

"A session not seen for this long is idle (Wagtail's EditingSession.IDLE_TIMEOUT)."
const EDITING_SESSION_IDLE_TIMEOUT = Dates.Minute(10)
"A session seen in this long is shown to others (Wagtail's AVAILABLE_TIMEOUT)."
const EDITING_SESSION_AVAILABLE_TIMEOUT = Dates.Minute(25)
"A session not seen for this long is deleted (Wagtail's STALE_TIMEOUT)."
const EDITING_SESSION_STALE_TIMEOUT = Dates.Hour(1)

"Whether the session hasn't pinged in the last 10 minutes (Wagtail's `is_idle`)."
editing_session_is_idle(s) = s.last_seen_at < timezone_now() - EDITING_SESSION_IDLE_TIMEOUT
"Whether the session has pinged in the last 25 minutes (Wagtail's `is_available`)."
editing_session_is_available(s) = s.last_seen_at >= timezone_now() - EDITING_SESSION_AVAILABLE_TIMEOUT
"The sessions seen in the last 25 minutes (Wagtail's `EditingSession.objects.available()`)."
available_editing_sessions() = filter(objects(EditingSession); last_seen_at__gte = timezone_now() - EDITING_SESSION_AVAILABLE_TIMEOUT)
"Delete the sessions not seen in the last hour (Wagtail's `EditingSession.cleanup()`)."
cleanup_editing_sessions!() = (delete!(filter(objects(EditingSession); last_seen_at__lt = timezone_now() - EDITING_SESSION_STALE_TIMEOUT)); nothing)

"A time as Python's `isoformat()` writes it (microseconds only when there are some)."
editing_session_isoformat(t::DateTime) =
    Dates.millisecond(t) == 0 ? Dates.format(t, dateformat"yyyy-mm-ddTHH:MM:SS") : Dates.format(t, dateformat"yyyy-mm-ddTHH:MM:SS.sss") * "000"
editing_session_isoformat(t) = string(t)

"The model whose content type an object's sessions are under: `Page` for every page (Wagtail's), else its own."
editing_session_model(@nospecialize(T::Type)) = is_page_model(T) ? Page : T

"The viewset (a snippet's or a ModelViewSet) of a model, or nothing: its permission policy says who may edit."
function editing_session_viewset(@nospecialize(T))
    vs = get(SNIPPET_VIEWSETS, T, nothing)
    vs === nothing || return vs
    for v in VIEWSETS
        v isa ModelViewSet && v.model === T && return v
    end
    nothing
end

"Whether the user may edit the object, as the ping checks it: a page's permissions, else its viewset's policy or its workflow's task."
function editing_session_can_edit(@nospecialize(obj), user)
    obj isa Model && is_page(obj) && return can_edit(page_permissions(specific(obj), user))
    vs = editing_session_viewset(typeof(obj))
    vs === nothing && throw(Http404("Not registered with the admin"))
    user_has_permission_for_instance(vs.permission_policy, user, "change", obj) && return true
    if is_workflow_model(typeof(obj))                                               # (a reviewer of its task)
        task = current_workflow_task(obj)
        return task !== nothing && user_can_access_editor(task, obj, user) === true
    end
    false
end

"Django's BooleanField's reading of a form value: true, false, or nothing when it isn't one."
function editing_session_bool(v)
    v === nothing && return false
    s = string(v)
    s in ("1", "true", "True", "t", "on") && return true
    s in ("", "0", "false", "False", "f") && return false
    nothing
end

"""
The ping (Wagtail's editing_sessions.ping, POST): updates (or makes) the user's session for the object, and answers
`session_id`, `ping_url`, `release_url`, `other_sessions` (a user's sessions merged into one, newest revision first, then
the ones editing, then the oldest) and `html`, the list. 404 for an unknown model or object, or one the user may not edit.
"""
function editing_session_ping_view(req::Request; app_label, model_name, object_id, session_id)
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    T = try
        Juango.get_model(app_label * "." * model_name)
    catch
        throw(Http404("No model $app_label.$model_name"))
    end
    key = Juango.parse_pk(T, Juango.Admin.admin_unquote(string(object_id)))
    obj = key === nothing ? nothing : first(filter(objects(T); pk = key))
    obj === nothing && throw(Http404("No such object"))
    editing_session_can_edit(obj, req.user) || throw(Http404("Not allowed"))
    ct = get_for_model(T)
    oid = Juango.pk_string(obj)
    session = first(filter(objects(EditingSession); id = session_id, user_id = req.user.pk, content_type_id = ct.id, object_id = oid))
    is_editing = editing_session_bool(get(req.POST, "is_editing", nothing))
    is_editing === nothing && return Juango.JsonResponse(Dict("error" => "Invalid data"); status = 400)
    if session === nothing
        session = create(EditingSession; user_id = req.user.pk, content_type_id = ct.id, object_id = oid, last_seen_at = timezone_now(), is_editing = is_editing)
    else
        session.last_seen_at = timezone_now()
        session.is_editing = is_editing
        save!(session)
    end
    others = order_by(exclude(filter(available_editing_sessions(); content_type_id = ct.id, object_id = oid); id = session.id), "-last_seen_at")
    lookup = Dict{Any,Dict{Symbol,Any}}()
    order = Any[]
    for s in others
        info = get(lookup, s.user_id, nothing)
        if info === nothing
            lookup[s.user_id] = Dict{Symbol,Any}(:session_id => s.id, :user => s.user, :last_seen_at => s.last_seen_at, :is_editing => s.is_editing,
                                                 :is_idle => editing_session_is_idle(s), :revision_id => nothing)
            push!(order, s.user_id)
        elseif s.is_editing
            info[:is_editing] = true
        end
    end
    revision_id = get(req.POST, "revision_id", nothing)
    if revision_id !== nothing && (is_revision_model(T) || is_page(obj))
        revs = object_revisions(obj)
        rid = tryparse(Int, string(revision_id))
        original = rid === nothing ? nothing : first(filter(revs; id = rid))
        original === nothing && throw(Http404("No such revision"))
        created_at = something(try                                                  # (invalid or missing: the revision's own)
                Juango.parse_datetime(string(get(req.POST, "revision_created_at", "")))
            catch
                nothing
            end, original.created_at)
        newest = first(order_by(filter(revs; created_at__gt = created_at), "-created_at", "-pk"))
        if newest !== nothing
            info = get(lookup, newest.user_id, nothing)
            if info === nothing
                lookup[newest.user_id] = Dict{Symbol,Any}(:session_id => nothing, :user => newest.user_id === nothing ? nothing : newest.user,
                                                          :last_seen_at => newest.created_at, :is_editing => false, :is_idle => false, :revision_id => newest.id)
                push!(order, newest.user_id)
            else
                info[:revision_id] = newest.id
                newest.created_at > info[:last_seen_at] && (info[:last_seen_at] = newest.created_at)
            end
        end
    end
    mine = get(lookup, req.user.pk, nothing)       # (the user's other window: shown only when it's editing or saved the newest revision)
    if mine !== nothing && !mine[:is_editing] && mine[:revision_id] === nothing
        delete!(lookup, req.user.pk)
    end
    infos = sort!(Dict{Symbol,Any}[lookup[k] for k in order if haskey(lookup, k)];
                  by = i -> (i[:revision_id] === nothing, !i[:is_editing], something(i[:session_id], typemax(Int))))
    Juango.JsonResponse(Dict{String,Any}(
        "session_id" => session.id,
        "ping_url" => editing_session_ping_url(T, object_id, session.id),
        "release_url" => admin_url("editing_sessions_release"; session_id = session.id),
        "other_sessions" => Any[Dict{String,Any}("session_id" => i[:session_id], "user" => editing_session_user_name(i[:user]),
                                                 "last_seen_at" => editing_session_isoformat(i[:last_seen_at]), "is_editing" => i[:is_editing],
                                                 "is_idle" => i[:is_idle], "revision_id" => i[:revision_id]) for i in infos],
        "html" => editing_sessions_list_html(req.user, infos)))
end

"The release (Wagtail's editing_sessions.release, POST): deletes the user's own session; `{}`."
function editing_session_release_view(req::Request; session_id)
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    delete!(filter(objects(EditingSession); id = session_id, user_id = req.user.pk))
    Juango.JsonResponse(Dict{String,Any}())
end

editing_session_ping_url(@nospecialize(T), object_id, session_id) =
    admin_url("editing_sessions_ping"; app_label = modelmeta(T).app, model_name = lowercase(modelmeta(T).name),
              object_id = string(object_id), session_id = session_id)
editing_session_user_name(u) = u === nothing ? gettext("System") : (n = user_display_name(u); isempty(n) ? gettext("System") : n)

"The other sessions' list (Wagtail's shared/editing_sessions/list.html): four avatars, then a count of the rest."
function editing_sessions_list_html(user, infos)
    e = Juango.escape_html
    io = IOBuffer()
    same(i) = i[:user] !== nothing && user !== nothing && i[:user].pk == user.pk
    print(io, "<ol class=\"w-editing-sessions__list\">\n")
    for i in Iterators.take(infos, 4)
        name = editing_session_user_name(i[:user])
        avatar = "<span class=\"w-editing-sessions__avatar" * (i[:is_idle] ? " w-editing-sessions__avatar--idle" : "") * "\" aria-hidden=\"true\">" *
                 e(uppercase(first(name, 1))) * "</span>"
        print(io, "<li>")
        if i[:revision_id] !== nothing
            msg = same(i) ? gettext("You saved a new version in another window") : fmt("%(user_name)s saved a new version", (; user_name = name))
            print(io, "<div class=\"w-editing-sessions__session w-editing-sessions__session--saved\" aria-label=\"", e(msg), "\">", avatar,
                  "<div class=\"w-editing-sessions__popup\"><div class=\"w-editing-sessions__message\">", e(msg), "</div>",
                  "<a href=\"\" target=\"_blank\" class=\"button button-small button-secondary\">", e(gettext("View latest version")), "</a></div></div>")
        elseif i[:is_editing]
            msg = same(i) ? gettext("You have unsaved changes in another window") : fmt("%(user_name)s has unsaved changes", (; user_name = name))
            print(io, "<div class=\"w-editing-sessions__session w-editing-sessions__session--editing\" aria-label=\"", e(msg), "\">", avatar,
                  "<div class=\"w-editing-sessions__popup\"><div class=\"w-editing-sessions__message\">", e(msg), "</div></div></div>")
        else
            print(io, "<button class=\"w-editing-sessions__session\" type=\"button\" data-controller=\"w-tooltip\">", avatar,
                  "<div class=\"w-editing-sessions__popup\" data-w-tooltip-target=\"content\" hidden><span class=\"w-editing-sessions__name\">", e(name),
                  "</span><span class=\"w-sr-only\">-</span><span>", e(i[:is_idle] ? gettext("Currently idle") : gettext("Currently viewing")), "</span></div></button>")
        end
        print(io, "</li>\n")
    end
    if length(infos) > 4
        n = length(infos) - 4
        summary = n == 1 ? gettext("One other user is currently viewing") : fmt("%(num_user)s other users are currently viewing", (; num_user = n))
        print(io, "<li><span id=\"w-editing-sessions-more-summary\" class=\"w-sr-only\">", e(summary), "</span>",
              "<details class=\"w-editing-sessions__session w-editing-sessions__session--more\"><summary class=\"w-editing-sessions__avatar\" ",
              "aria-describedby=\"w-editing-sessions-more-summary\">+", n, "</summary><ol class=\"w-editing-sessions__more-list\">")
        for i in Iterators.drop(infos, 4)
            print(io, "<li class=\"w-editing-sessions__list-item\"><span>", e(editing_session_user_name(i[:user])), "</span></li>")
        end
        print(io, "</ol></details></li>\n")
    end
    print(io, "</ol>\n")
    if !isempty(infos) && infos[1][:revision_id] !== nothing
        name = editing_session_user_name(infos[1][:user])
        title = same(infos[1]) ? gettext("You saved a new version in another window") : fmt("%(user_name)s saved a new version", (; user_name = name))
        sub = same(infos[1]) ? gettext("Proceeding will overwrite the changes you made in that window.") :
                               fmt("Proceeding will overwrite the changes made by %(user_name)s.", (; user_name = name))
        print(io, "<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"#title-text-w-save-confirmation-dialog\" ",
              "data-w-teleport-mode-value=\"textContent\">", e(title), "</template>\n",
              "<template data-controller=\"w-teleport\" data-w-teleport-target-value=\"#subtitle-w-save-confirmation-dialog\" ",
              "data-w-teleport-mode-value=\"textContent\"><span>", e(uppercasefirst(sub)), "</span> <span>",
              e(gettext("Alternatively, you can view the latest version in a new tab.")), "</span></template>\n")
    end
    String(take!(io))
end

"""
    editing_sessions_module(req, obj; revision = nothing) -> SafeString

For an edit view (Wagtail's EditingSessionsModule): deletes the stale sessions, makes the user's session for the object,
and returns the module's form (the ping and release URLs, the interval, the revision being edited).
"""
function editing_sessions_module(req, @nospecialize(obj); revision = nothing)
    cleanup_editing_sessions!()
    T = editing_session_model(typeof(obj))
    session = create(EditingSession; user_id = req.user.pk, content_type_id = get_for_model(T).id, object_id = Juango.pk_string(obj),
                     last_seen_at = timezone_now(), is_editing = false)
    e = Juango.escape_html
    quoted = Juango.Admin.admin_quote(Juango.pk_string(obj))
    ping_url = editing_session_ping_url(T, quoted, session.id)
    release_url = admin_url("editing_sessions_release"; session_id = session.id)
    interval = get(settings, :WAGTAIL_EDITING_SESSION_PING_INTERVAL, 10000)
    actions = join(["w-session:ping->w-swap#submit", "visibilitychange@document->w-session#dispatchVisibilityState",
                    "w-session:visible->w-session#ping", "w-session:visible->w-session#addInterval", "w-session:hidden->w-session#clearInterval",
                    "beforeunload@window->w-session#pause", "pagehide@window->w-action#sendBeacon",
                    "w-unsaved:add@document->w-session#setUnsavedChanges", "w-unsaved:clear@document->w-session#setUnsavedChanges",
                    "w-swap:json->w-session#updateSessionData", "w-swap:success->w-session#setNetworkIntercept", "w-swap:error->w-session#setNetworkIntercept",
                    "w-autosave:save@document->w-session#pause", "w-autosave:success@document->w-session#updateSessionData",
                    "w-autosave:success@document->w-session#resume", "w-autosave:success@document->w-session#setNetworkIntercept",
                    "w-autosave:error@document->w-session#resume", "w-autosave:error@document->w-session#setNetworkIntercept",
                    "w-autosave:deactivated@document->w-session#ping"], " ")
    io = IOBuffer()
    print(io, "<form method=\"post\" class=\"w-editing-sessions\" data-controller=\"w-swap w-action w-session\" data-w-swap-target-value=\"#w-editing-sessions\" ",
          "data-w-swap-src-value=\"", e(ping_url), "\" data-w-swap-json-path-value=\"html\" data-w-swap-defer-value=\"true\" data-w-action-continue-value=\"true\" ",
          "data-w-action-url-value=\"", e(release_url), "\" data-w-session-interval-value=\"", interval, "\" data-action=\"", actions, "\">\n",
          "<input type=\"checkbox\" name=\"is_editing\" value=\"1\" data-w-session-target=\"unsavedChanges\" hidden />\n")
    if revision !== nothing
        print(io, "<input type=\"hidden\" name=\"revision_id\" value=\"", revision.id, "\" data-w-session-target=\"revisionId\" />\n",
              "<input type=\"hidden\" name=\"revision_created_at\" value=\"", e(revision_created_at_iso(revision)),
              "\" data-w-session-target=\"revisionCreatedAt\" />\n")
    end
    print(io, "<div id=\"w-editing-sessions\">", editing_sessions_list_html(req.user, Dict{Symbol,Any}[]), "</div>\n</form>")
    # (the script that pings, Wagtail's w-session controller)
    print(io, "\n", render_to_string("cms/admin/includes/editing_sessions.html", Dict{String,Any}()))
    SafeString(String(take!(io)))
end

"The editing sessions' URLs, in the editor's namespace (Wagtail's wagtailadmin_editing_sessions)."
cms_editing_sessions_urls(v) = Any[
    Juango.path("editing-sessions/ping/<str:app_label>/<str:model_name>/<str:object_id>/<int:session_id>/", v(editing_session_ping_view);
                name = "editing_sessions_ping"),
    Juango.path("editing-sessions/release/<int:session_id>/", v(editing_session_release_view); name = "editing_sessions_release")]
