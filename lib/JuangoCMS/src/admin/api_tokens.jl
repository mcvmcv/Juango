# The editor's API tokens (Wagtail's wagtail.users.views.api_tokens, APITokenViewSet): the Settings menu's "API tokens"
# (order 602) lists the tokens the user may manage (filtered by owner, when made, when last used, revoked), makes new
# ones (the plaintext is shown once, on the response to the form), renames them, revokes them (the row is kept: it no
# longer authenticates) and shows their history. Its URLs are the editor's, `cmsadmin:api_tokens_*`, under api-tokens/.
#
# Permissions as Wagtail's: the APIToken model's (`cms.add_apitoken`, `change_`, `delete_`, `view_`); a user manages their
# own tokens, and others' only with the user model's change permission, never a superuser's unless a superuser.

api_token_policy() = ModelPermissionPolicy(APIToken)
api_tokens_url(name; kw...) = admin_url("api_tokens_" * name; kw...)
"The user model's change permission (Wagtail's `change_user_perm`)."
function tk3_change_user_perm()
    U = Juango.get_user_model()
    modelmeta(U).app * ".change_" * model_name_of(U)
end
tk3_has_perm(user, codename) = Juango.has_perm(user, "cms." * codename)

"""
    user_can_manage_token(current_user, token_owner, codename) -> Bool

Whether a user may manage another's tokens with an APIToken permission (`"add_apitoken"`, `"delete_apitoken"`; Wagtail's
`user_can_manage_token`): the permission, and their own tokens, or the user model's change permission (but a
superuser's tokens only for a superuser).
"""
function user_can_manage_token(current, owner, codename)
    tk3_has_perm(current, codename) || return false
    current.pk == owner.pk && return true
    Juango.has_perm(current, tk3_change_user_perm()) || return false
    is_superuser(owner) && !is_superuser(current) && return false
    true
end
"""
    get_manageable_token_owners(user)

The users whose tokens a user may make and manage (Wagtail's `get_manageable_token_owners`): all (but superusers, for
one who isn't) with the user model's change permission, else themselves.
"""
function get_manageable_token_owners(user)
    U = Juango.get_user_model()
    if Juango.has_perm(user, tk3_change_user_perm())
        qs = objects(U)
        is_superuser(user) || (qs = filter(qs; is_superuser = false))
        return qs
    end
    filter(objects(U); pk = user.pk)
end
"The tokens a user may manage."
tk3_queryset(user) = filter(objects(APIToken), Q(user_id__in = collect(values_list(get_manageable_token_owners(user), :pk; flat = true))))
tk3_require(req, actions...) = user_has_any_permission(api_token_policy(), req.user, collect(actions)) || throw(Juango.PermissionDenied())
function tk3_token(req, pk)
    i = tryparse(Int, string(pk))
    # (one token: its user loaded when a view reads it, the revoke, history and usage views don't)
    t = i === nothing ? nothing : first(filter(tk3_queryset(req.user); id = i))
    t === nothing && throw(Http404("No API token matches the given query."))
    t
end
tk3_breadcrumbs(label = nothing, sublabel = nothing) = label === nothing ? Any[Dict{String,Any}("url" => "", "title" => gettext("API tokens"))] :
    Any[Dict{String,Any}("url" => api_tokens_url("index"), "title" => gettext("API tokens")),
        Dict{String,Any}("url" => "", "title" => label, (sublabel === nothing ? () : ("sublabel" => sublabel,))...)]
tk3_owner_name(u) = u === nothing ? "" : user_display_name_of(u)

"The Settings menu's item (Wagtail's APITokenViewSet's, order 602): for those with any APIToken permission."
api_tokens_menu_item(req) =
    MenuItem(gettext("API tokens"), () -> api_tokens_url("index"); name = "api_tokens", icon_name = "key", order = 602,
             is_shown = r -> user_has_any_permission(api_token_policy(), r.user, ["add", "change", "delete", "view"]))

"Register the token admin's menu item, log actions and command (once): from the cms app's `ready`."
function register_api_tokens_admin!()
    any(f -> f === api_tokens_menu_item, get_hooks("register_settings_menu_item")) ||
        register_hook!(api_tokens_menu_item, "register_settings_menu_item"; order = 602)
    any(f -> f === register_api_token_log_actions, get_hooks("register_log_actions")) ||
        register_hook!(register_api_token_log_actions, "register_log_actions")
    register_api_tokens_command!()
end
function register_api_token_log_actions(reg)
    register_log_action!(reg, "wagtail.apitoken.create", gettext("Create API token"), gettext("API token created"))
    register_log_action!(reg, "wagtail.apitoken.revoke", gettext("Revoke API token"), gettext("API token revoked"))
end

# --- the listing (Wagtail's IndexView with APITokenFilterSet) ---------------------------------------------------------------

tk3_date(s) = (s === nothing || isempty(s)) ? nothing : tryparse(Date, s)
"The listing's filters (Wagtail's APITokenFilterSet): `user` (several), `created_from`/`_to`, `last_used_at_from`/`_to`, `revoked`."
function tk3_filter(req, qs)
    g = req.GET
    users = String[u for u in Juango.getlist(g, "user") if !isempty(u)]
    isempty(users) || (qs = filter(qs, Q(user_id__in = Any[something(tryparse(Int, u), -1) for u in users])))
    for (field, name) in ((:created, "created"), (:last_used_at, "last_used_at"))
        from, to = tk3_date(get(g, name * "_from", nothing)), tk3_date(get(g, name * "_to", nothing))
        from === nothing || (qs = filter(qs; Dict{Symbol,Any}(Symbol(string(field) * "__gte") => DateTime(from))...))
        to === nothing || (qs = filter(qs; Dict{Symbol,Any}(Symbol(string(field) * "__lt") => DateTime(to) + Dates.Day(1))...))
    end
    r = get(g, "revoked", "")
    lowercase(r) in ("true", "1", "yes") && (qs = filter(qs; revoked_at__isnull = false))
    lowercase(r) in ("false", "0", "no") && (qs = filter(qs; revoked_at__isnull = true))
    qs
end
tk3_when(d) = d === nothing ? "" : Dates.format(d isa DateTime ? d : DateTime(d), "d u yyyy HH:MM")

function api_tokens_index_view(req::Request)
    tk3_require(req, "add", "change", "delete", "view")
    qs = order_by(tk3_filter(req, select_related(tk3_queryset(req.user), :user)), "-created", "-id")
    paginator = Juango.Paginator(qs, 20)
    page_obj = Juango.get_page(paginator, get(req.GET, "p", "1"))
    can_change = user_has_permission(api_token_policy(), req.user, "change")
    can_delete = user_has_permission(api_token_policy(), req.user, "delete")
    rows = Any[Dict{String,Any}("prefix" => t.prefix, "name" => t.name, "user" => tk3_owner_name(t.user), "created" => tk3_when(t.created),
                                "last_used_at" => t.last_used_at === nothing ? gettext("Never") : tk3_when(t.last_used_at),
                                "revoked_at" => tk3_when(t.revoked_at), "revoked" => t.revoked_at !== nothing,
                                "edit_url" => can_change ? api_tokens_url("edit"; pk = t.id) : nothing,
                                "revoke_url" => can_delete && t.revoked_at === nothing ? api_tokens_url("delete"; pk = t.id) : nothing,
                                "history_url" => api_tokens_url("history"; pk = t.id))
               for t in page_obj.object_list]
    owners = Any[Dict{String,Any}("id" => string(u.pk), "name" => tk3_owner_name(u), "checked" => string(u.pk) in Juango.getlist(req.GET, "user"))
                 for u in order_by(get_manageable_token_owners(req.user), "pk")]
    g = req.GET
    render_admin(req, "api_tokens/index.html", gettext("API tokens"); rows = rows, page_obj = page_obj, paginator = paginator, owners = owners,
                 add_url = user_has_permission(api_token_policy(), req.user, "add") ? api_tokens_url("add") : nothing,
                 created_from = get(g, "created_from", ""), created_to = get(g, "created_to", ""),
                 last_used_at_from = get(g, "last_used_at_from", ""), last_used_at_to = get(g, "last_used_at_to", ""),
                 revoked = get(g, "revoked", ""), header_icon = "key", breadcrumbs = tk3_breadcrumbs(),
                 prev_url = page_obj.has_previous ? req.path * images_query_with(req, "p" => page_obj.number - 1) : nothing,
                 next_page_url = page_obj.has_next ? req.path * images_query_with(req, "p" => page_obj.number + 1) : nothing)
end

# --- creating (Wagtail's APITokenForm and CreateView) ---------------------------------------------------------------------

"The new token's form (Wagtail's APITokenForm): its name, and its owner among the users the editor may manage."
function api_token_form(user; data = nothing)
    owners = get_manageable_token_owners(user)
    Juango.Form([:name => Juango.CharField(max_length = 255, label = gettext("Name"), required = true),
                 :user => Juango.ModelChoiceField(order_by(owners, "pk"); label = gettext("User"), required = true)];
                data = data, initial = Dict{Symbol,Any}(:user => user.pk), name = "APITokenForm")
end

function api_tokens_add_view(req::Request)
    tk3_require(req, "add")
    form = api_token_form(req.user; data = req.method == "POST" ? req.POST : nothing)
    title = gettext("New: API token")
    if req.method == "POST" && Juango.is_valid(form)
        owner = form.cleaned_data[:user]
        user_can_manage_token(req.user, owner, "add_apitoken") || throw(Juango.PermissionDenied())
        token, plaintext = atomic() do
            t, p = create_api_token!(; user = owner, name = form.cleaned_data[:name])
            log_action(t, "wagtail.apitoken.create"; user = req.user)
            t, p
        end
        return render_admin(req, "api_tokens/created.html", gettext("API token created"); object = token, token = plaintext,
                            header_icon = "key", index_url = api_tokens_url("index"), breadcrumbs = tk3_breadcrumbs(gettext("API token created")))
    end
    render_admin(req, "api_tokens/add.html", title; form = form, form_html = SafeString(image_form_html(form)), header_icon = "key", action_url = api_tokens_url("add"),
                 breadcrumbs = tk3_breadcrumbs(title))
end

# --- editing (renaming), revoking, history and usage ------------------------------------------------------------------------

"The edit form (Wagtail's: the token's name only)."
api_token_edit_form(token; data = nothing) = Juango.ModelForm(APIToken; data = data, instance = token, fields = [:name])

function api_tokens_edit_view(req::Request; pk)
    tk3_require(req, "change")
    token = tk3_token(req, pk)
    form = api_token_edit_form(token; data = req.method == "POST" ? req.POST : nothing)
    if req.method == "POST" && Juango.is_valid(form)
        t = atomic() do
            t = save!(form)
            log_action(t, "wagtail.edit"; user = req.user)
            t
        end
        Juango.Messages.success!(req, fmt("API token '%(object)s' updated.", (; object = t.name)); fail_silently = true)
        return Juango.HttpResponseRedirect(api_tokens_url("index"))
    end
    can_revoke = token.revoked_at === nothing && user_has_permission(api_token_policy(), req.user, "delete")
    render_admin(req, "api_tokens/edit.html", fmt("Editing: %(object)s", (; object = token.name)); form = form, form_html = SafeString(image_form_html(form)), object = token, header_icon = "key",
                 token_status = token.revoked_at === nothing ? gettext("Active") : gettext("Revoked"),
                 last_used = token.last_used_at === nothing ? gettext("Never") : lowercase(created_display(token.last_used_at)),
                 owner = tk3_owner_name(token.user), action_url = api_tokens_url("edit"; pk = token.id),
                 revoke_url = can_revoke ? api_tokens_url("delete"; pk = token.id) : nothing,
                 history_url = api_tokens_url("history"; pk = token.id), breadcrumbs = tk3_breadcrumbs(token.name))
end

"Revoke a token (Wagtail's RevokeView): a confirmation, then `revoke_api_token!` (the row stays, for the audit trail)."
function api_tokens_delete_view(req::Request; pk)
    tk3_require(req, "delete")
    token = tk3_token(req, pk)
    if req.method == "POST"
        user_can_manage_token(req.user, token.user, "delete_apitoken") || throw(Juango.PermissionDenied())
        atomic() do
            revoke_api_token!(token)
            log_action(token, "wagtail.apitoken.revoke"; user = req.user)
        end
        Juango.Messages.success!(req, fmt("API token '%(name)s' revoked.", (; name = token.name)); fail_silently = true)
        return Juango.HttpResponseRedirect(api_tokens_url("index"))
    end
    render_admin(req, "api_tokens/confirm_revoke.html", gettext("Revoke"); object = token, header_icon = "key", subtitle = token.name,
                 action_url = api_tokens_url("delete"; pk = token.id), edit_url = api_tokens_url("edit"; pk = token.id),
                 breadcrumbs = tk3_breadcrumbs(gettext("Revoke"), token.name))
end

function api_tokens_history_view(req::Request; pk, results_only::Bool = false)
    tk3_require(req, "add", "change", "delete")
    token = tk3_token(req, pk)
    urls = (; edit = nothing, view = nothing, revert = nothing, compare = nothing, unschedule = nothing)
    ctx = history_context(req, token, get_logs_for_instance(token); urls = urls, can_unschedule = false, revisions = false, draftstate = false,
                          previewable = false, index_url = api_tokens_url("history"; pk = token.id),
                          results_url = api_tokens_url("history_results"; pk = token.id))
    results_only && return render_admin(req, "shared/history_listing.html", gettext("History"); model = APIToken, ctx...)
    render_admin(req, "snippets/history.html", gettext("History"); model = APIToken, header_icon = "key", subtitle = token.name,
                 edit_url = api_tokens_url("edit"; pk = token.id), breadcrumbs = tk3_breadcrumbs(gettext("History"), token.name), ctx...)
end
api_tokens_history_results_view(req::Request; pk) = api_tokens_history_view(req; pk = pk, results_only = true)

"A token's usage (Wagtail's UsageView): nothing refers to a token, so only when it was last used."
function api_tokens_usage_view(req::Request; pk)
    tk3_require(req, "add", "change", "delete")
    token = tk3_token(req, pk)
    render_admin(req, "api_tokens/usage.html", gettext("Usage"); object = token, header_icon = "key", subtitle = token.name,
                 last_used = token.last_used_at === nothing ? gettext("Never") : lowercase(created_display(token.last_used_at)),
                 breadcrumbs = tk3_breadcrumbs(gettext("Usage"), token.name))
end

cms_api_tokens_admin_urls(v) = Any[
    Juango.path("api-tokens/", v(api_tokens_index_view); name = "api_tokens_index"),
    Juango.path("api-tokens/new/", v(api_tokens_add_view); name = "api_tokens_add"),
    Juango.path("api-tokens/edit/<int:pk>/", v(api_tokens_edit_view); name = "api_tokens_edit"),
    Juango.path("api-tokens/delete/<int:pk>/", v(api_tokens_delete_view); name = "api_tokens_delete"),
    Juango.path("api-tokens/history/<int:pk>/", v(api_tokens_history_view); name = "api_tokens_history"),
    Juango.path("api-tokens/history-results/<int:pk>/", v(api_tokens_history_results_view); name = "api_tokens_history_results"),
    Juango.path("api-tokens/usage/<int:pk>/", v(api_tokens_usage_view); name = "api_tokens_usage"),
]

# --- the api_tokens command (Wagtail's `manage.py api_tokens`) ----------------------------------------------------------------

"""
    api_tokens_command(subcommand; user = nothing, name = nothing, json = false, include_revoked = false, id = nothing,
                       prefix = nothing, io = stdout)

Manage the v3 API's tokens (Wagtail's `api_tokens` command, `juango api_tokens <create|list|revoke> ...`): `create` (with
`user`, a username, and `name`) prints the new token, or with `json` a JSON object of it; `list` (`user`,
`include_revoked`) prints the tokens, one per line; `revoke` takes `id`, or `user` (and `prefix`), and must match one
active token. Errors are `Juango.CommandError`s.
"""
function api_tokens_command(sub; user = nothing, name = nothing, json::Bool = false, include_revoked::Bool = false, id = nothing,
                            prefix = nothing, io::IO = stdout)
    U = Juango.get_user_model()
    function get_user(n)
        u = first(filter(objects(U); Dict{Symbol,Any}(Juango.username_field(U) => n)...))
        u === nothing && throw(Juango.CommandError("No user found with $(Juango.username_field(U))='$n'"))
        u
    end
    if sub == "create"
        (user === nothing || name === nothing) && throw(Juango.CommandError("Error: the following arguments are required: --user, --name"))
        t, plaintext = create_api_token!(; user = get_user(user), name = name)
        log_action(t, "wagtail.apitoken.create"; data = Dict{String,Any}("source" => "management_command"))
        if json
            println(io, Juango.JSON.json(ODict{String,Any}("token" => plaintext, "prefix" => t.prefix, "name" => t.name,
                                                           "user" => Juango.get_username(t.user), "created" => string(t.created))))
        else
            println(io, plaintext)
        end
    elseif sub == "list"
        qs = order_by(select_related(objects(APIToken), :user), "-created", "-id")
        user === nothing || (qs = filter(qs; user_id = get_user(user).pk))
        include_revoked || (qs = filter(qs; revoked_at__isnull = true))
        for t in qs
            println(io, join([string(t.id), t.prefix, t.name, Juango.get_username(t.user), string(t.created),
                              t.last_used_at === nothing ? "never" : string(t.last_used_at), t.revoked_at === nothing ? "active" : "revoked"], "\t"))
        end
    elseif sub == "revoke"
        qs = filter(objects(APIToken); revoked_at__isnull = true)
        if id !== nothing
            qs = filter(qs; id = id)
        elseif user !== nothing
            qs = filter(qs; user_id = get_user(user).pk)
            prefix === nothing || (qs = filter(qs; prefix = prefix))
        else
            throw(Juango.CommandError("Specify --id, or --user (optionally with --prefix)."))
        end
        ts = collect(qs)
        isempty(ts) && throw(Juango.CommandError("No matching active token found."))
        length(ts) > 1 && throw(Juango.CommandError("$(length(ts)) active tokens match; narrow it down with --id or --prefix."))
        revoke_api_token!(ts[1])
        log_action(ts[1], "wagtail.apitoken.revoke"; data = Dict{String,Any}("source" => "management_command"))
        println(io, "Revoked token $(ts[1].prefix)… ($(ts[1].name)).")
    else
        throw(Juango.CommandError("Error: argument subcommand: invalid choice: '$sub' (choose from 'create', 'list', 'revoke')"))
    end
    nothing
end
function register_api_tokens_command!()
    Juango.register_command!("api_tokens"; help = "Manage Wagtail API tokens", requires_system_checks = Any[],
        arguments = [Juango.arg("subcommand"; choices = ["create", "list", "revoke"], help = "create, list or revoke"),
                     Juango.arg("--user"; help = "The user (their username)"), Juango.arg("--name"; help = "A label for the token"),
                     Juango.arg("--json"; action = :store_true, help = "Output a JSON object instead of the bare token"),
                     Juango.arg("--include-revoked"; action = :store_true, help = "Include revoked tokens"),
                     Juango.arg("--id"; type = Int, help = "Token ID"), Juango.arg("--prefix"; help = "Token prefix (see list output)")]) do o
        api_tokens_command(o.subcommand; user = o.user, name = o.name, json = o.json, include_revoked = o.include_revoked, id = o.id,
                           prefix = o.prefix, io = Juango.cmd_stdout())
    end
end
