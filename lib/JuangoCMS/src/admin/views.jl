# The editor's interface (Wagtail's wagtail.admin page views): the explorer, creating and editing pages (drafts,
# publishing, scheduling, previews), revisions, deleting, unpublishing, moving, copying, reordering, locking, and a
# page chooser. Its URLs come from `cms_admin_urls()`, named in the "cmsadmin" namespace:
#
#     urlpatterns = [path("cms-admin/", include_urls(cms_admin_urls())), image_serve_urls()..., cms_urls()...]
#
# A user needs the "cms.access_admin" permission (or to be a superuser), then page permissions (permissions.jl).

admin_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
const ADMIN_TEMPLATES = "cms/admin/"

"The user may use the editor: active, and a superuser or with the cms.access_admin permission."
user_has_admin_access(u) = is_active_user(u) && (is_superuser(u) || Juango.has_perm(u, "cms.access_admin"))

"""
An editor view: a user who isn't logged in goes to the login page; one without access is told so; a view's
PermissionDenied sends the user to the dashboard with a message (as Wagtail's admin does). It runs in a log context of
the request's user (audit_log.jl: Wagtail's `require_admin_access`).
"""
function cms_view(view; public::Bool = false)
    Juango.login_not_required(Juango.never_cache(function (req; kw...)
        if !public
            u = req.user
            Juango.is_authenticated(u) || return reject_admin_request(req)
            if !user_has_admin_access(u)
                ajax_request(req) || Juango.Messages.error!(req, gettext("You do not have permission to access the admin"); fail_silently = true)
                return reject_admin_request(req)
            end
        end
        try
            public ? view(req; kw...) : with_admin_preferences(() -> with_log_context(_ -> view(req; kw...); user = req.user), req)
        catch e
            e isa Juango.PermissionDenied || rethrow()
            Juango.Messages.error!(req, gettext("Sorry, you do not have permission to access this area."); fail_silently = true)
            Juango.HttpResponseRedirect(admin_url("home"))
        end
    end))
end

ajax_request(req) = something(Juango.header(req, "X-Requested-With"), "") == "XMLHttpRequest"
"The editor's login URL: `WAGTAILADMIN_LOGIN_URL` (a path or a URL name), else its own login page."
admin_login_url() = Juango.resolve_login_url(something(get(settings, :WAGTAILADMIN_LOGIN_URL, nothing), admin_url("login")))
"""
A request the editor turns away (Wagtail's `reject_request`): a 403 for an AJAX request, else the login page with `next`.
"""
reject_admin_request(req) = ajax_request(req) ? Juango.HttpResponseForbidden() : Juango.redirect_to_login(req, admin_login_url())

"""
Run an editor view in the user's admin language and time zone (their profile's: Wagtail's LocaleMiddleware for the admin
and its time zone activation), keeping the profile for the page's theme.
"""
function with_admin_preferences(f, req)
    Juango.is_authenticated(req.user) || return f()
    # (the profile's preferences, or the defaults without making one: Wagtail's `getattr(user, "wagtail_userprofile", None)`)
    p = something(first(filter(objects(UserProfile); user_id = req.user.pk)), UserProfile(; user_id = req.user.pk))
    req.meta[:cms_user_profile] = p
    tz = Juango.settings.USE_TZ && !isempty(p.current_time_zone) ? p.current_time_zone : nothing
    Juango.with_language(preferred_language(p)) do
        tz === nothing ? f() : Juango.with_timezone(f, tz)
    end
end
"The profile's theme classes on the admin's <html> (Wagtail's `w-theme-... w-density-... w-contrast-...`)."
function admin_theme_classes(req)
    p = get(req.meta, :cms_user_profile, nothing)
    p === nothing ? "w-theme-system w-density-default w-contrast-system" : "w-theme-$(p.theme) w-density-$(p.density) w-contrast-$(p.contrast)"
end

"The context every editor page has."
admin_context(req, title; kw...) = merge!(Dict{String,Any}("title" => title, "request" => req, "user" => req.user,
                                                          "admin_home_url" => admin_url("home"),
                                                          "explorer_root_url" => admin_url("explore_root"),
                                                          "admin_menu_items" => admin_menu_items(req),
                                                          "sidebar_collapsed" => get(req.COOKIES, "wagtail_sidebar_collapsed", "0") == "1",
                                                          "admin_theme_classes" => admin_theme_classes(req), "account_url" => admin_url("account"),
                                                          "dismissibles_url" => admin_url("dismissibles")),
                                          Dict{String,Any}(string(k) => v for (k, v) in kw))
"The sidebar's items (admin/menu.jl): the `register_admin_menu_item` hooks' MenuItems or Dicts the user may see, in order."
admin_menu_items(req) = menu_items_for_request(ADMIN_MENU, req)
render_admin(req, template, title; status = 200, kw...) = render(req, ADMIN_TEMPLATES * template, admin_context(req, title; kw...); status = status)
# (several names, the first found: full names, as a viewset's template lookup gives them, viewset_features.jl)
render_admin(req, templates::AbstractVector, title; status = 200, kw...) = render(req, templates, admin_context(req, title; kw...); status = status)

"A page by id, as its own type (404 when there's none)."
function admin_page(id)
    i = id isa Integer ? id : tryparse(Int, string(id))
    p = i === nothing ? nothing : first(filter(objects(Page); id = i))
    p === nothing && throw(Http404("No page with id $id"))
    specific(p)
end

"The `next` URL of the request, when it's safe to go to (Wagtail's `get_valid_next_url_from_request`)."
function next_url(req)
    n = get(req.method == "POST" ? req.POST : req.GET, "next", nothing)
    n === nothing && req.method == "POST" && (n = get(req.GET, "next", nothing))
    (n === nothing || isempty(n)) && return nothing
    Juango.url_has_allowed_host_and_scheme(n, Set([Juango.get_host(req)])) ? String(n) : nothing
end
redirect_to(url) = Juango.HttpResponseRedirect(url)
"A `next` URL in a query string, its slashes kept (as Django's `urlencode` filter)."
next_quote(n) = replace(Juango.urlquote(n), "%2F" => "/")
explore_url(p) = p === nothing || p.depth == 1 ? admin_url("explore_root") : admin_url("explore"; parent_page_id = p.id)
explore_url_of_parent(p) = (q = get_parent(p); q === nothing ? admin_url("explore_root") : admin_url("explore"; parent_page_id = q.id))
title_of(p) = something(p.draft_title === nothing || isempty(p.draft_title) ? nothing : p.draft_title, p.title)
"""
    admin_display_title(page) -> String

A page's title in the editor (Wagtail's `get_admin_display_title`): by default its draft's (`default_admin_display_title`;
the root's is \"Root\"). A page type can have its own, shown wherever the editor names one of its pages, even one read
as a plain `Page` (it's loaded as its own type then, as Wagtail's `specific_deferred`):

    JuangoCMS.admin_display_title(p::EventPage) = JuangoCMS.default_admin_display_title(p) * " (single event)"
"""
function admin_display_title(@nospecialize(p))
    if is_page(p)
        C = specific_class(p)
        C === nothing || C === typeof(p) || !has_own_admin_display_title(C) || return admin_display_title(specific(p))
    end
    default_admin_display_title(p)
end
"`default_admin_display_title(page)`: its draft's title (its title without one); the root's is \"Root\"."
default_admin_display_title(@nospecialize(p)) = p.depth == 1 ? "Root" : title_of(p)
"Whether a page type has an `admin_display_title` of its own."
has_own_admin_display_title(@nospecialize(C::Type)) =
    which(admin_display_title, Tuple{C}).sig != Tuple{typeof(admin_display_title),Any}
fmt(s, d) = Juango.interpolate(gettext(s), Dict{String,Any}(string(k) => v for (k, v) in pairs(d)))

"The breadcrumbs to a page: its ancestors from the user's explorable root."
function breadcrumbs(req, page)
    root = explorable_root_page(req.user)
    out = Any[]
    root === nothing && return out
    for a in ancestor_of(objects(Page), page; inclusive = true)
        startswith(a.path, root.path) || continue
        push!(out, Dict{String,Any}("title" => admin_display_title(a), "url" => explore_url(a), "id" => a.id))
    end
    out
end

"What the editor shows of a page in a list."
function page_row(req, p)
    perms = page_permissions(p, req.user)
    Dict{String,Any}("page" => p, "id" => p.id, "title" => admin_display_title(p), "status" => status_string(p),
                     "type" => page_type_display_name(p), "updated" => p.latest_revision_created_at,
                     "url" => page_url(p), "edit_url" => admin_url("edit"; page_id = p.id), "explore_url" => explore_url(p),
                     "can_edit" => can_edit(perms), "can_add" => can_add_subpage(perms), "can_delete" => can_delete(perms),
                     "can_move" => can_move(perms), "can_copy" => can_copy(perms), "can_unpublish" => can_unpublish(perms),
                     "has_children" => p.numchild > 0, "locked" => p.locked, "live" => p.live,
                     "is_private" => exists(get_view_restrictions(p)), "is_alias" => p.alias_of_id !== nothing,
                     "listing_buttons" => SafeString(buttons_html(page_listing_buttons(req, p), req)))   # (admin_hooks.jl: the hooks' buttons)
end

# --- the dashboard ---------------------------------------------------------------------------------------------

"""
    recent_edits(user) -> Vector{Tuple{DateTime,Page}}

The pages the user edited last, each with the time of their last edit, most recent first (Wagtail's `RecentEditsPanel`'s
`last_edits`): from the audit log's \"wagtail.edit\" entries (copying or publishing isn't editing), at most
`WAGTAILADMIN_RECENT_EDITS_LIMIT` (5) of them, each page as its own type; a page that's gone is left out.
"""
function recent_edits(user)
    (user === nothing || user.id === nothing) && return Tuple{Any,Any}[]
    limit = Int(get(settings, :WAGTAILADMIN_RECENT_EDITS_LIMIT, 5))
    last_edit_dates = collect(order_by(annotate(values(filter(objects(PageLogEntry); user = user.id, action = "wagtail.edit"), :page_id);
                                                latest_date = Juango.Max(:timestamp)), "-latest_date")[1:limit])
    ids = Any[r[:page_id] for r in last_edit_dates]
    pages = Dict{Any,Any}()
    if !isempty(ids)
        ps = collect(specific(filter(objects(Page); id__in = ids)))
        annotate_approved_schedule!(ps)
        prefetch_workflow_states!(ps)
        foreach(p -> pages[p.id] = p, ps)
    end
    Tuple{Any,Any}[(r[:latest_date], pages[r[:page_id]]) for r in last_edit_dates if haskey(pages, r[:page_id])]
end
"The rows of the dashboard's \"Your most recent edits\" (Wagtail's recent_edits.html): privacy and locales in a query each."
function recent_edit_rows(req, edits)
    isempty(edits) && return Any[]
    restricted = String[string(x) for x in values_list(objects(PageViewRestriction), :page__path; flat = true)]
    locales = i18n_enabled() ? Dict{Any,String}(l.id => l.language_code for l in objects(Locale)) : Dict{Any,String}()
    map(edits) do (at, p)
        url = p.live === true ? page_url(p, req) : nothing
        Dict{String,Any}("page" => p, "title" => admin_display_title(p), "last_edited_at" => at,
                         "edit_url" => admin_url("edit"; page_id = p.id), "status" => status_string(p), "live" => p.live === true,
                         "live_url" => url, "locked" => p.locked === true, "is_private" => any(r -> startswith(p.path, r), restricted),
                         "locale" => get(locales, p.locale_id, nothing),
                         "draft_url" => p.has_unpublished_changes === true && is_previewable(p) ? admin_url("view_draft"; page_id = p.id) : nothing)
    end
end

function home_view(req::Request)
    root = explorable_root_page(req.user)
    # (Wagtail's LockedPagesPanel: the pages the user has locked)
    locked = collect(order_by(filter(objects(Page); locked = true, locked_by = req.user.id), "-locked_at"))
    render_admin(req, "home.html", gettext("Dashboard"); homepage_panels_context(req)..., last_edits = recent_edit_rows(req, recent_edits(req.user)),
                 locked_pages = Any[merge!(page_row(req, specific(p)), Dict{String,Any}("locked_at" => p.locked_at,
                                                                                       "unlock_url" => admin_url("unlock"; page_id = p.id)))
                                    for p in locked],
                 root_page = root, pages_count = count(pages_user_has_any_permission_for(req.user, ["change", "add"])),
                 site_summary = render_site_summary(req),                                  # (site_summary.jl)
                 workflow_dashboard_panels(req)...)      # (workflows.jl: "Awaiting your review", "Your pages and snippets in a workflow")
end

# --- logging in -------------------------------------------------------------------------------------------------

function login_view(req::Request)
    if req.method == "GET" && user_has_admin_access(req.user)
        return redirect_to(something(next_url(req), admin_url("home")))
    end
    Juango.LoginView(template = ADMIN_TEMPLATES * "login.html", redirect_url = admin_url("home"),
                     form_class = login_form_class(),                    # (admin_hooks.jl: WAGTAILADMIN_USER_LOGIN_FORM)
                     extra_context = r -> merge!(admin_context(r, gettext("Sign in")),
                                                 Dict{String,Any}("password_reset_url" => password_reset_enabled() ? admin_url("password_reset") : nothing)))(req)
end
"Log out (Wagtail's LogoutView): a POST, then to the login page (`WAGTAILADMIN_LOGIN_URL`'s, when set)."
function logout_view(req::Request)
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    Juango.logout!(req)
    Juango.Messages.success!(req, gettext("You have been successfully logged out."); fail_silently = true)
    redirect_to(admin_login_url())
end

# --- the explorer -------------------------------------------------------------------------------------------------

const EXPLORER_ORDERINGS = ["title", "-title", "content_type", "-content_type", "live", "-live", "latest_revision_created_at",
                            "-latest_revision_created_at", "ord"]

explore_root_view(req::Request) = explore_view(req; parent_page_id = nothing)
function explore_view(req::Request; parent_page_id = nothing)
    root = explorable_root_page(req.user)
    parent = if parent_page_id === nothing
        root === nothing ? throw(Juango.PermissionDenied()) : specific(root)
    else
        admin_page(parent_page_id)
    end
    # (a page outside what the user may explore: the explorer starts at their root instead)
    root === nothing && throw(Juango.PermissionDenied())
    startswith(parent.path, root.path) || return redirect_to(admin_url("explore"; parent_page_id = root.id))
    explorer_listing(req, parent)            # (explorer.jl: searching, filtering, ordering and bulk actions)
end

# --- creating a page --------------------------------------------------------------------------------------------

function add_subpage_view(req::Request; parent_page_id)
    parent = admin_page(parent_page_id)
    can_add_subpage(page_permissions(parent, req.user)) || throw(Juango.PermissionDenied())
    types = sort!([(verbose_type_name(T), modelmeta(T).app, lowercase(string(nameof(T))), page_option(T, :page_description, ""))
                   for T in creatable_subpage_models(specific_class(parent)) if can_create_at(T, parent)]; by = t -> lowercase(t[1]))
    if length(types) == 1
        _, app, model, _ = types[1]
        return redirect_to(admin_url("add"; app = app, model = model, parent_page_id = parent.id))
    end
    nxt = next_url(req)
    render_admin(req, "pages/add_subpage.html", fmt("Create a page in %(title)s", (title = admin_display_title(parent),));
                 parent_page = parent, next = nxt,
                 page_types = Any[Dict{String,Any}("name" => n, "app" => a, "model" => m, "description" => d,
                                                   "url" => admin_url("add"; app = a, model = m, parent_page_id = parent.id) *
                                                            (nxt === nothing ? "" : "?next=" * next_quote(nxt)))
                                  for (n, a, m, d) in types])
end

"The page type a URL's app and model name (Wagtail's content type natural key) are, or a 404."
function page_type_of(app, model)
    ct = first(filter(objects(ContentType); app_label = app, model = model))
    ct === nothing && throw(Http404("No content type $app.$model"))
    T = model_class(ct)
    (T === nothing || !is_page_model(T)) && throw(Http404("$app.$model isn't a page type"))
    T
end

"Which of the editor's buttons was pressed: publish (when allowed) or save a draft."
action_of(req, can_pub::Bool) = (v = get(req.POST, "action-publish", ""); !isempty(v) && can_pub) ? "publish" : "save"

function create_view(req::Request; app, model, parent_page_id)
    parent = admin_page(parent_page_id)
    pp = page_permissions(parent, req.user)
    can_add_subpage(pp) || throw(Juango.PermissionDenied())
    T = page_type_of(app, model)
    T in creatable_subpage_models(specific_class(parent)) || throw(Juango.PermissionDenied())
    can_create_at(T, parent) || throw(Juango.PermissionDenied())
    r = hook_response(req, run_hook("before_create_page", req, parent, T), gettext("Request to create page was blocked by hook."))
    r === nothing || return r
    page = T(; owner = req.user)
    page.locale = create_locale(req, parent)                          # (i18n.jl)
    nxt = next_url(req)
    if req.method == "POST"
        action = action_of(req, can_publish_subpage(pp))
        # (submitting it for moderation, to its parent's workflow: Wagtail's CreateView `submit_action`, workflows.jl)
        submit = action != "publish" && page_create_submits(req, parent)
        form = page_form(T; data = req.POST, files = req.FILES, instance = page, parent_page = parent, deferred = action == "save" && !submit)
        if page_form_valid(form)
            page = save!(form; commit = false)
            if submit
                page.live = false
                page = add_child!(parent, page)
                page_form_save_m2m!(form)
                set_default_privacy_setting!(page, req)
                save_revision!(page; user = req.user, log_action = true)
                start_workflow!(get_workflow(page), page, req.user)
                save_comment_subscription!(form, page, req.user)
                Juango.Messages.success!(req, fmt("Page '%(page_title)s' created and submitted for moderation.", (page_title = admin_display_title(page),));
                                         fail_silently = true)
                r = run_hook("after_create_page", req, page)
                r === nothing || return r
                return redirect_to(something(nxt, explore_url_of_parent(page)))
            end
            if action == "publish"
                page = add_child!(parent, page)
                page_form_save_m2m!(form)
                save_comment_subscription!(form, page, req.user)    # (admin/comments.jl)
                set_default_privacy_setting!(page, req)            # (privacy.jl)
                rev = save_revision!(page; user = req.user, log_action = true)
                r = run_hook("before_publish_page", req, page)
                r === nothing || return r
                publish!(rev; user = req.user)
                page = admin_page(page.id)
                r = run_hook("after_publish_page", req, page)
                r === nothing || return r
                if page.go_live_at !== nothing && page.go_live_at > timezone_now()
                    Juango.Messages.success!(req, fmt("Page '%(page_title)s' created and scheduled for publishing.", (page_title = admin_display_title(page),)); fail_silently = true)
                else
                    Juango.Messages.success!(req, fmt("Page '%(page_title)s' created and published.", (page_title = admin_display_title(page),)); fail_silently = true)
                end
                r = run_hook("after_create_page", req, page)
                r === nothing || return r
                return redirect_to(something(nxt, explore_url_of_parent(page)))
            end
            page.live = false
            page = Base.ScopedValues.with(PAGE_SAVE_CLEAN => false) do
                add_child!(parent, page)
            end
            page_form_save_m2m!(form)
            set_default_privacy_setting!(page, req)
            save_comment_subscription!(form, page, req.user)
            rev = save_revision!(page; user = req.user, log_action = true, clean = false)
            if wants_json(req)              # (autosave: autosave.jl)
                r = run_hook("after_create_page", req, page)
                is_json_response(r) && return r
                return page_json_success(req, page, form, rev; creating = true)
            end
            Juango.Messages.success!(req, fmt("Page '%(page_title)s' created.", (page_title = admin_display_title(page),)); fail_silently = true)
            r = run_hook("after_create_page", req, page)
            r === nothing || return r
            return redirect_to(admin_url("edit"; page_id = page.id) * (nxt === nothing ? "" : "?next=" * next_quote(nxt)))
        end
        wants_json(req) && return json_error("validation_error", gettext("There are validation errors, click save to highlight them."))
        Juango.Messages.error!(req, gettext("The page could not be created due to validation errors."); fail_silently = true)
        return render_edit_form(req, "pages/create.html", form, T, page, parent; nxt, has_unsaved_changes = true,
                                create_locale_extras(req, parent, T, page)..., page_create_workflow_extras(parent)...)
    end
    send(init_new_page, T; page = page, parent = parent)
    form = page_form(T; instance = page, parent_page = parent)
    render_edit_form(req, "pages/create.html", form, T, page, parent; nxt, create_locale_extras(req, parent, T, page)...,
                     page_create_workflow_extras(parent)...)       # (workflows.jl)
end

"Sent when the editor starts a new page (Wagtail's `init_new_page`): `page` (not saved yet) and `parent`."
const init_new_page = Signal("init_new_page")

function render_edit_form(req, template, form, T, page, parent; nxt = nothing, has_unsaved_changes = false, kw...)
    creating = page.id === nothing
    pp = creating ? page_permissions(parent, req.user) : page_permissions(page, req.user)
    can_pub = creating ? can_publish_subpage(pp) : can_publish(pp)
    title = creating ? fmt("New %(page_type)s", (page_type = verbose_type_name(T),)) :
                       fmt("Editing %(page_type)s: %(title)s", (page_type = verbose_type_name(T), title = admin_display_title(page)))
    preview_url = creating ? admin_url("preview_on_add"; app = modelmeta(T).app, model = lowercase(string(nameof(T))), parent_page_id = parent.id) :
                             admin_url("preview_on_edit"; page_id = page.id)
    latest = creating ? nothing : latest_revision_of(get(objects(Page); id = page.id))      # (autosave.jl: the form's loaded revision)
    menu = page_action_menu_context(req, page, parent, creating, merge(Dict{Symbol,Any}(kw), Dict{Symbol,Any}(:can_publish => can_pub)))   # (admin_hooks.jl)
    render_admin(req, template, title; form = form, page = page, parent_page = parent, menu...,
                 preview_panel_context(page, preview_url)...,                               # (previews.jl)
                 autosave_enabled = autosave_enabled(), autosave_interval = autosave_interval(),
                 loaded_revision_id = latest === nothing ? nothing : latest.id, loaded_revision_created_at = revision_created_at_iso(latest),
                 page_class = T, page_type = verbose_type_name(T), next = nxt, can_publish = can_pub,
                 panels = SafeString(render_panel(bound_panels(edit_handler(T), req.user), form; instance = page)),
                 has_unsaved_changes = has_unsaved_changes, breadcrumbs = breadcrumbs(req, parent),
                 checks_panel = isempty(preview_modes(page)) ? nothing : SafeString(checks_side_panel_html(req, page)),     # (content_checker.jl)
                 multipart = form_has_files(form), page_usage_context(page)..., comments_context(req, form, T)..., kw...)     # (comments: admin/comments.jl)
end
"The status side panel's usage (Wagtail's): \"Referenced N times\", linking to the page's usage view (nothing for a new page)."
function page_usage_context(page)
    page.id === nothing && return (; usage_url = nothing, usage_text = nothing)
    n = length(get_grouped_references_to(page))
    (; usage_url = admin_url("usage"; page_id = page.id),
       usage_text = fmt(Juango.ngettext("Referenced %(count)s time", "Referenced %(count)s times", n), (; count = n)))
end
"Whether a page form has a file input (its InlinePanels' children too, those the editor may add included)."
form_has_files(form::Juango.Form) = any(f -> f.kind in (:file, :image), form.fields)
form_has_files(cf::ClusterForm) = form_has_files(cf.form) || any(cfs -> form_has_files(Juango.empty_form(cfs)), values(cf.formsets))

# --- editing a page ---------------------------------------------------------------------------------------------

function edit_view(req::Request; page_id, revision = nothing)
    real = admin_page(page_id)
    perms = page_permissions(real, req.user)
    can_edit(perms) || throw(Juango.PermissionDenied())
    T = typeof(real)
    parent = specific(get_parent(real))
    r = hook_response(req, run_hook("before_edit_page", req, real), gettext("Request to edit page was blocked by hook."))
    r === nothing || return r
    # (an alias isn't edited: its page says so, and a POST is refused, as Wagtail's edit_alias.html)
    if real.alias_of_id !== nothing
        req.method == "POST" && return HttpResponse(""; status = 405)
        return render_edit_form(req, "pages/edit_alias.html", page_form(T; instance = real, parent_page = parent), T, real, parent;
                                nxt = next_url(req), locked_for_user = page_locked(perms), edit_extras(req, real, perms)...)
    end
    page_subscription!(real, req.user)                     # (admin/comments.jl)
    page = revision === nothing ? latest_revision_as_object(real) : revision_object(revision)
    locked = page_locked(perms)
    nxt = next_url(req)
    if req.method == "POST"
        # (an autosave that would replace a newer revision: autosave.jl)
        wants_json(req) && revision_out_of_date(req, latest_revision_of(real)) && return outdated_revision_error()
        wf = editor_workflow_post(req, real, perms)        # (a workflow action: workflows.jl)
        if wf.name == "cancel_workflow" && (locked || !page_form_valid(page_form(T; data = req.POST, files = req.FILES, instance = page, parent_page = parent)))
            # (the submitter may cancel even when the page is locked for them, or the form invalid: Wagtail's form_invalid)
            cancel_workflow!(wf.state; user = req.user)
            Juango.Messages.success!(req, fmt("Workflow on page '%(page_title)s' has been cancelled.", (; page_title = admin_display_title(real))); fail_silently = true)
            perms = page_permissions(real, req.user)
            form = page_form(T; data = req.POST, files = req.FILES, instance = page, parent_page = parent)
            page_form_valid(form)
            return render_edit_form(req, "pages/edit.html", form, T, page, parent; nxt, locked_for_user = page_locked(perms), has_unsaved_changes = true,
                                    edit_extras(req, real, perms)...)
        end
        if wf.unavailable && !locked
            Juango.Messages.error!(req, gettext("The workflow action could not be performed as the workflow state has changed."); fail_silently = true)
            form = page_form(T; data = req.POST, files = req.FILES, instance = page, parent_page = parent)
            page_form_valid(form)
            return render_edit_form(req, "pages/edit.html", form, T, page, parent; nxt, locked_for_user = locked, has_unsaved_changes = true,
                                    edit_extras(req, real, perms)...)
        end
        if locked
            wants_json(req) && return json_error("locked", gettext("The page could not be saved as it is locked."))
            Juango.Messages.error!(req, gettext("The page could not be saved as it is locked"); fail_silently = true)
            form = page_form(T; data = req.POST, files = req.FILES, instance = page, parent_page = parent)
            page_form_valid(form)
            return render_edit_form(req, "pages/edit.html", form, T, page, parent; nxt, locked_for_user = true, has_unsaved_changes = true,
                                    edit_extras(req, real, perms)...)
        end
        action = action_of(req, can_publish(perms))
        form = page_form(T; data = req.POST, files = req.FILES, instance = page, parent_page = parent, deferred = action == "save" && wf.name === nothing)
        valid = page_form_valid(form)
        has_changes = valid && Juango.has_changed(form)     # (Wagtail's has_content_changes: comments are logged then)
        if valid && wf.name !== nothing
            page = save!(form; commit = !real.live)
            save_comment_subscription!(form, page, req.user)
            return page_workflow_action!(req, real, page, form, wf, revision, nxt; has_changes)
        elseif valid
            # (a page that isn't live is saved itself too, as Wagtail's: the live one only by publishing)
            # (overwriting the revision an earlier autosave made, if the form says so: autosave.jl)
            saved = try
                atomic() do
                    ow = overwrite_revision_of(req, real)
                    p = save!(form; commit = !real.live)
                    save_comment_subscription!(form, p, req.user)
                    (p, save_revision!(p; user = req.user, log_action = true, clean = action == "publish", previous_revision = revision,
                                       overwrite_revision = ow))
                end
            catch e
                e isa Juango.PermissionDenied || rethrow()
                wants_json(req) && return json_error("invalid_revision", e.msg)
                Juango.Messages.error!(req, e.msg; fail_silently = true)
                return render_edit_form(req, "pages/edit.html", form, T, page, parent; nxt, locked_for_user = locked, has_unsaved_changes = true,
                                        revision = revision, edit_extras(req, real, perms)...)
            end
            page, rev = saved
            prev = revision
            if action == "publish"
                r = run_hook("before_publish_page", req, page)
                r === nothing || return r
                publish!(rev; user = req.user, previous_revision = prev)
                process_comment_changes!(req, page, form, rev, has_changes)
                page = admin_page(page.id)
                r = run_hook("after_publish_page", req, page)
                r === nothing || return r
                if page.go_live_at !== nothing && page.go_live_at > timezone_now()
                    msg = prev === nothing ? "Page '%(page_title)s' has been scheduled for publishing." :
                                             "Version from %(timestamp)s of page '%(page_title)s' has been scheduled for publishing."
                else
                    msg = prev === nothing ? "Page '%(page_title)s' has been published." :
                                             "Version from %(timestamp)s of page '%(page_title)s' has been published."
                end
                Juango.Messages.success!(req, fmt(msg, (page_title = admin_display_title(page), timestamp = prev === nothing ? "" : revision_timestamp(prev))); fail_silently = true)
                r = run_hook("after_edit_page", req, page)
                r === nothing || return r
                return redirect_to(something(nxt, explore_url_of_parent(page)))
            end
            process_comment_changes!(req, page, form, rev, has_changes)
            if wants_json(req)
                r = run_hook("after_edit_page", req, page)
                is_json_response(r) && return r
                return page_json_success(req, page, form, rev; creating = false, nxt)
            end
            msg = prev === nothing ? "Page '%(page_title)s' has been updated." :
                                     "Page '%(page_title)s' has been replaced with version from %(timestamp)s."
            Juango.Messages.success!(req, fmt(msg, (page_title = admin_display_title(page), timestamp = prev === nothing ? "" : revision_timestamp(prev))); fail_silently = true)
            r = run_hook("after_edit_page", req, page)
            r === nothing || return r
            return redirect_to(admin_url("edit"; page_id = page.id) * (nxt === nothing ? "" : "?next=" * next_quote(nxt)))
        end
        wants_json(req) && return json_error("validation_error", gettext("There are validation errors, click save to highlight them."))
        Juango.Messages.error!(req, gettext("The page could not be saved due to validation errors."); fail_silently = true)
        return render_edit_form(req, "pages/edit.html", form, T, page, parent; nxt, locked_for_user = locked, has_unsaved_changes = true,
                                revision = revision, edit_extras(req, real, perms)...)
    end
    revision === nothing && hydrating(req) && return render_page_partials(req, real; nxt)     # (a create view that autosaved: autosave.jl)
    form = page_form(T; instance = page, parent_page = parent)
    revision === nothing || Juango.Messages.warning!(req, fmt("You are viewing a previous version of this page from <b>%(created_at)s</b> by %(user)s",
                                                      (created_at = revision_timestamp(revision), user = revision_user(revision))); fail_silently = true)
    render_edit_form(req, "pages/edit.html", form, T, page, parent; nxt, locked_for_user = locked, revision = revision,
                     editing_sessions = editing_sessions_module(req, real; revision = latest_revision_of(real)),     # (editing_sessions.jl)
                     edit_extras(req, real, perms)...)
end
revision_timestamp(r) = Dates.format(r.created_at isa DateTime ? r.created_at : DateTime(r.created_at), "d u yyyy HH:MM")
revision_user(r) = r.user_id === nothing ? gettext("system") : string(r.user)

"The edit page's extra context: the live page, its status, lock and the actions the user may take."
function edit_extras(req, real, perms)
    lk = real.locked ? real.locked_by : nothing
    (; live_page = real, page_status = status_string(real), page_url = page_url(real),
       can_delete = can_delete(perms), can_unpublish = can_unpublish(perms), can_lock = can_lock(perms),
       can_unlock = can_unlock(perms), user_has_lock = user_has_lock(perms), locked_by = lk,
       can_view_revisions = can_view_revisions(perms), scheduled_revision = scheduled_revision(real),
       is_public = !exists(get_view_restrictions(real)),
       privacy_url = can_set_view_restrictions(perms) ? admin_url("set_privacy"; page_id = real.id) : nothing,
       locale_selector = edit_locale_selector(req, real), header_buttons = page_header_buttons(req, real),     # (i18n.jl)
       page_workflow_extras(req, real, perms)...)     # (workflows.jl: the workflow's state and actions)
end

# --- previews ---------------------------------------------------------------------------------------------------

post_pairs(post) = Any[Any[k, v] for k in keys(post) for v in Juango.getlist(post, k)]
function pairs_post(ps)
    q = Juango.QueryDict()
    for (k, v) in ps
        Juango.appendlist!(q, string(k), v)
    end
    q
end

"""
The editor's preview (Wagtail's PreviewOnCreate/PreviewOnEdit): a POST keeps the form's data when it's valid and says
whether it is, and whether the last valid data is there to show (JSON; a page without a title or slug gets a placeholder
one); a GET shows the page as it would be, in `?mode=`; a DELETE forgets the data.
"""
function preview_view(req, T, page, parent, key; editing::Bool = false)
    req.method == "DELETE" && return clear_preview_data(req, key)                  # (form_state.jl)
    function preview_form(q)
        q = pairs_post(post_pairs(q))
        isempty(strip(string(get(q, "title", "")))) && (q["title"] = gettext("Placeholder title"))
        isempty(strip(string(get(q, "slug", "")))) && (q["slug"] = string(uuid4()))
        page_form(T; data = q, files = req.FILES, instance = page, parent_page = parent, deferred = true)
    end
    if req.method == "POST"
        valid = page_form_valid(preview_form(req.POST))
        valid && store_preview_data!(req, key, post_pairs(req.POST))
        stored = valid ? nothing : preview_data(req, key)
        available = valid || (stored !== nothing && page_form_valid(preview_form(pairs_post(stored))))
        return Juango.JsonResponse(Dict("is_valid" => valid, "is_available" => available))
    end
    unavailable() = render(req, ADMIN_TEMPLATES * "pages/preview_error.html", admin_context(req, gettext("Preview not available")))
    data = preview_data(req, key)
    data === nothing && return unavailable()
    form = preview_form(pairs_post(data))
    page_form_valid(form) || return unavailable()
    obj = save!(form; commit = false)
    editing && (req.meta[:cms_is_editing] = true)                                  # (the userbar leaves out "Edit this page")
    get(req.GET, "in_preview_panel", "") == "true" && (req.meta[:cms_in_preview_panel] = true)
    obj.id === nothing && (obj.path = parent.path * "ZZZZ"; obj.depth = parent.depth + 1; set_url_path!(obj, parent))   # (Wagtail sets url_path too)
    serve_preview(obj, req)
end
function preview_on_add_view(req::Request; app, model, parent_page_id)
    parent = admin_page(parent_page_id)
    can_add_subpage(page_permissions(parent, req.user)) || throw(Juango.PermissionDenied())
    T = page_type_of(app, model)
    preview_frame_sameorigin(req, preview_view(req, T, T(; owner = req.user), parent, PreviewTarget(T, nothing, parent.id); editing = true))
end
function preview_on_edit_view(req::Request; page_id)
    real = admin_page(page_id)
    can_edit(page_permissions(real, req.user)) || throw(Juango.PermissionDenied())
    preview_frame_sameorigin(req, preview_view(req, typeof(real), latest_revision_as_object(real), specific(get_parent(real)),
                                               PreviewTarget(typeof(real), real.id); editing = true))
end

"""
A page as the site would show it, for the editor (Wagtail's `serve_preview`): its template with its context. `mode` is
one of the page's `preview_modes` (the request's `?mode=`; a form page's "landing" shows its landing page).
"""
function serve_preview(page, req, mode = get(req.GET, "mode", default_preview_mode(page)))
    req.meta[:cms_is_preview] = true
    is_routable_page(page) && return serve_routable_preview(page, req, mode)      # (routable_page/models.jl)
    t = page_preview_template(page, req, string(mode))
    t === nothing ? serve(page, req) : TemplateResponse(req, t, get_context(page, req))
end
"Whether the request is the editor's preview (Wagtail's `request.is_preview`)."
is_preview(req) = get(req.meta, :cms_is_preview, false) === true

function view_draft_view(req::Request; page_id)
    real = admin_page(page_id)
    perms = page_permissions(real, req.user)
    (can_edit(perms) || can_publish(perms)) || throw(Juango.PermissionDenied())
    serve_preview(latest_revision_as_object(real), req)
end

# --- revisions --------------------------------------------------------------------------------------------------

function revisions_index_view(req::Request; page_id)
    page = admin_page(page_id)
    perms = page_permissions(page, req.user)
    can_edit(perms) || throw(Juango.PermissionDenied())
    revs = collect(order_by(page_revisions(page), "-created_at", "-id"))
    render_admin(req, "pages/revisions/index.html", fmt("Revisions of %(title)s", (title = admin_display_title(page),));
                 page = page, breadcrumbs = breadcrumbs(req, page),
                 revisions = Any[Dict{String,Any}("revision" => r, "id" => r.id, "created_at" => r.created_at, "user" => revision_user(r),
                                                  "is_live" => page.live_revision_id == r.id, "is_latest" => page.latest_revision_id == r.id,
                                                  "scheduled" => r.approved_go_live_at,
                                                  "preview_url" => admin_url("revisions_view"; page_id = page.id, revision_id = r.id),
                                                  "revert_url" => admin_url("revisions_revert"; page_id = page.id, revision_id = r.id))
                                 for r in revs])
end
function page_revision(page, revision_id)
    r = first(filter(page_revisions(page); id = something(tryparse(Int, string(revision_id)), 0)))
    r === nothing && throw(Http404("No revision $revision_id"))
    r
end
function revisions_view_view(req::Request; page_id, revision_id)
    page = admin_page(page_id)
    perms = page_permissions(page, req.user)
    (can_edit(perms) || can_publish(perms)) || throw(Juango.PermissionDenied())
    rev = page_revision(page, revision_id)
    req.meta[:cms_revision_id] = rev.id                                            # (the userbar: the page's links)
    serve_preview(revision_object(rev), req)
end
revisions_revert_view(req::Request; page_id, revision_id) =
    edit_view(req; page_id = page_id, revision = page_revision(admin_page(page_id), revision_id))

# --- deleting and unpublishing ------------------------------------------------------------------------------------

function delete_view(req::Request; page_id)
    page = admin_page(page_id)
    can_delete(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    r = run_hook("before_delete_page", req, page)
    r === nothing || return r
    nxt = next_url(req)
    n = count(get_descendants(page))
    # (deleting many pages at once asks for the site's name, as Wagtail's WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT)
    site_name = get(settings, :WAGTAIL_SITE_NAME, nothing)
    confirm_site_name = site_name !== nothing && n + 1 >= get(settings, :WAGTAILADMIN_UNSAFE_PAGE_DELETION_LIMIT, 10)
    cascade = pages_to_cascade(page, "delete")                        # (i18n.jl: with WAGTAIL_I18N_ENABLED)
    tr = cascade_delete_context(page, cascade, n)
    usage = usage_summary(page, admin_url("usage"; page_id = page.id))  # (usage.jl: a protected reference refuses the delete)
    tr = merge(tr, usage)
    if req.method == "POST"
        usage.is_protected && throw(Juango.PermissionDenied())
        typed = get(req.POST, "confirm_site_name", "")
        if !isempty(typed) && typed != string(site_name)
            Juango.Messages.error!(req, fmt("Please type '%(site_name)s' to confirm.", (site_name = site_name,)); fail_silently = true)
            return render_admin(req, "pages/confirm_delete.html", fmt("Delete %(title)s", (title = admin_display_title(page),));
                                page = page, descendant_count = n, total_count = n + 1, confirm_site_name = confirm_site_name,
                                site_name = site_name, next = nxt, breadcrumbs = breadcrumbs(req, page), tr...)
        end
        parent = get_parent(page)
        title = admin_display_title(page)
        delete_page!(page)
        delete_cascade!(parent, cascade)
        Juango.Messages.success!(req, fmt("Page '%(page_title)s' deleted.", (page_title = title,)); fail_silently = true)
        r = run_hook("after_delete_page", req, page)
        r === nothing || return r
        return redirect_to(something(nxt, explore_url(parent)))
    end
    render_admin(req, "pages/confirm_delete.html", fmt("Delete %(title)s", (title = admin_display_title(page),));
                 page = page, descendant_count = n, total_count = n + 1, confirm_site_name = confirm_site_name,
                 site_name = site_name, next = nxt, breadcrumbs = breadcrumbs(req, page), tr...)
end

"A page's usage (Wagtail's pages UsageView): for users who may edit the page."
function page_usage_view(req::Request; page_id)
    page = admin_page(page_id)
    can_edit(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    title = admin_display_title(page) * " (" * string(modelmeta(typeof(page)).verbose_name) * ")"
    bs = breadcrumbs(req, page)
    isempty(bs) || (bs[end]["title"] = title)
    push!(bs, Dict{String,Any}("url" => "", "title" => gettext("Usage"), "sublabel" => title))
    render_usage_view(req, page; usage_url = admin_url("usage"; page_id = page.id), title = title, header_icon = "doc-empty-inverse",
                      edit_url = admin_url("edit"; page_id = page.id), breadcrumbs = bs)
end

function unpublish_view(req::Request; page_id)
    page = admin_page(page_id)
    can_unpublish(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    r = run_hook("before_unpublish_page", req, page)
    r === nothing || return r
    nxt = next_url(req)
    live_descendants = count(live(filter(get_descendants(page); alias_of__isnull = true)))   # (aliases go with their pages)
    cascade = pages_to_cascade(page, "unpublish")                     # (i18n.jl: with WAGTAIL_I18N_ENABLED)
    if req.method == "POST"
        include = !isempty(get(req.POST, "include_descendants", ""))
        unpublish!(page; user = req.user, include_descendants = include)
        foreach(p -> p.live === true && unpublish!(p; user = req.user, include_descendants = include), cascade)
        Juango.Messages.success!(req, fmt("Page '%(page_title)s' unpublished.", (page_title = admin_display_title(page),)); fail_silently = true)
        r = run_hook("after_unpublish_page", req, page)
        r === nothing || return r
        return redirect_to(something(nxt, explore_url_of_parent(page)))
    end
    render_admin(req, "pages/confirm_unpublish.html", fmt("Unpublish %(title)s", (title = admin_display_title(page),));
                 page = page, live_descendant_count = live_descendants, next = nxt, breadcrumbs = breadcrumbs(req, page),
                 translation_count = length(cascade),
                 translation_descendant_count = sum((count(live(filter(get_descendants(p); alias_of__isnull = true))) for p in cascade); init = 0))
end

# --- locking ------------------------------------------------------------------------------------------------------

function lock_view(req::Request; page_id)
    page = admin_page(page_id)
    can_lock(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    if !page.locked
        lock_page!(page, req.user)
        log_action(page, "wagtail.lock"; user = req.user)
        Juango.Messages.success!(req, fmt("Page '%(page_title)s' is now locked.", (page_title = admin_display_title(page),)); fail_silently = true)
    end
    redirect_to(something(next_url(req), explore_url_of_parent(page)))
end
function unlock_view(req::Request; page_id)
    page = admin_page(page_id)
    can_unlock(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    if page.locked
        unlock_page!(page)
        log_action(page, "wagtail.unlock"; user = req.user)
        Juango.Messages.success!(req, fmt("Page '%(page_title)s' is now unlocked.", (page_title = admin_display_title(page),)); fail_silently = true)
    end
    redirect_to(something(next_url(req), explore_url_of_parent(page)))
end

# --- moving -------------------------------------------------------------------------------------------------------

"A page from a form's chooser input (the id of a page), or nothing."
chosen_page(v) = (i = v === nothing ? nothing : tryparse(Int, strip(string(v))); i === nothing ? nothing : (p = first(filter(objects(Page); id = i)); p === nothing ? nothing : specific(p)))

function move_view(req::Request; page_id)
    page = admin_page(page_id)
    perms = page_permissions(page, req.user)
    can_move(perms) || throw(Juango.PermissionDenied())
    errors = String[]
    if req.method == "POST"
        dest = chosen_page(get(req.POST, "new_parent_page", nothing))
        if dest === nothing
            push!(errors, gettext("This field is required."))
        else
            return redirect_to(admin_url("move_confirm"; page_to_move_id = page.id, destination_id = dest.id))
        end
    end
    parent = specific(get_parent(page))
    targets = join(model_label.(allowed_parent_page_models(typeof(page))), ",")
    render_admin(req, "pages/move.html", fmt("Move %(title)s", (title = admin_display_title(page),));
                 page = page, parent_page = parent, errors = errors, breadcrumbs = breadcrumbs(req, page),
                 chooser = SafeString(chooser_html("page", "new_parent_page", parent, gettext("Choose a new parent page"); target = targets) *
                                      "<input type=\"hidden\" data-can-choose-root=\"1\">"))
end

function move_confirm_view(req::Request; page_to_move_id, destination_id)
    page = admin_page(page_to_move_id)
    dest = admin_page(destination_id)
    perms = page_permissions(page, req.user)
    can_move(perms) || throw(Juango.PermissionDenied())
    if !slug_is_available(page.slug, dest, page)
        Juango.Messages.error!(req, fmt("The slug '%(page_slug)s' is already in use at the selected parent page. Make sure the slug is unique and try again.",
                               (page_slug = page.slug,)); fail_silently = true)
        return redirect_to(admin_url("move"; page_id = page.id))
    end
    r = run_hook("before_move_page", req, page, dest)
    r === nothing || return r
    cascade = pages_to_cascade(page, "move")                          # (i18n.jl: with WAGTAIL_I18N_ENABLED)
    if req.method == "POST"
        # (the move itself is checked, as Wagtail's MovePageAction: a refusal is a PermissionDenied)
        can_move_to(perms, dest) || throw(Juango.PermissionDenied())
        old_parent = get_parent(page)
        move_page!(page, dest, "last-child")
        move_cascade!(old_parent, dest, cascade)
        Juango.Messages.success!(req, fmt("Page '%(page_title)s' moved.", (page_title = admin_display_title(page),)); fail_silently = true)
        r = run_hook("after_move_page", req, admin_page(page.id))
        r === nothing || return r
        return redirect_to(admin_url("explore"; parent_page_id = dest.id))
    end
    render_admin(req, "pages/confirm_move.html", fmt("Move %(title)s", (title = admin_display_title(page),));
                 page = page, destination = dest, descendant_count = count(get_descendants(page)), breadcrumbs = breadcrumbs(req, page),
                 translations_to_move_count = count(p -> p.alias_of_id === nothing, cascade))
end

# --- reordering ---------------------------------------------------------------------------------------------------

"Move a page to `?position=N` among its siblings (Wagtail's set_page_position): before the sibling there, or last."
function set_page_position_view(req::Request; page_to_move_id)
    page = admin_page(page_to_move_id)
    parent = get_parent(page)
    can_reorder_children(page_permissions(parent, req.user)) || throw(Juango.PermissionDenied())
    req.method == "POST" || return HttpResponseNotAllowed(["POST"])
    pos = tryparse(Int, get(req.GET, "position", ""))
    if pos === nothing                        # (no position, or not a number: to the end, as Wagtail's)
        move_page!(page, parent, "last-child")
    else
        siblings = collect(order_by(get_children(parent), "path"))
        old = findfirst(s -> s.id == page.id, siblings)
        target = 0 <= pos < length(siblings) ? siblings[pos + 1] : nothing
        if target === nothing || old === nothing || pos + 1 == length(siblings)
            move_page!(page, parent, "last-child")
        elseif target.id != page.id
            # (moving down, the page goes after the sibling at the position: before the one after it)
            if old - 1 < pos
                move_page!(page, siblings[pos + 1], "right")
            else
                move_page!(page, target, "left")
            end
        end
    end
    HttpResponse("")
end

# --- copying ------------------------------------------------------------------------------------------------------

"""
    copy_form_initial(page, user) -> Dict

The copy form's initial values for a page (Wagtail's `copy_form_class`, a CopyForm subclass's `__init__`): \"new_title\",
\"new_slug\", \"new_parent_page\", \"copy_subpages\", \"publish_copies\" and \"alias\". By default
(`default_copy_form_initial`) the page's title, slug and parent, copying its subpages. A page type's method changes
them, as Wagtail's auto-incrementing slug example:

    function JuangoCMS.copy_form_initial(p::BlogPage, user)
        vals = default_copy_form_initial(p, user)
        n = 2
        while !slug_is_available(p.slug * "-" * string(n), get_parent(p)); n += 1; end
        vals["new_slug"] = p.slug * "-" * string(n)
        vals
    end

`clean_copy_form!(page, values, errors, user)` checks a submitted copy form further (errors is a Dict of field names
to messages: add to it).
"""
copy_form_initial(@nospecialize(page), user) = default_copy_form_initial(page, user)
default_copy_form_initial(@nospecialize(page), user) =
    Dict{String,Any}("new_title" => page.title, "new_slug" => page.slug, "new_parent_page" => specific(get_parent(page)),
                     "copy_subpages" => true, "publish_copies" => false, "alias" => false)
"A page type's own checks of a submitted copy form (see `copy_form_initial`): none by default."
clean_copy_form!(@nospecialize(page), values, errors, user) = nothing

function copy_view(req::Request; page_id)
    page = admin_page(page_id)
    parent = specific(get_parent(page))
    perms = page_permissions(page, req.user)
    can_copy(perms) || throw(Juango.PermissionDenied())
    r = run_hook("before_copy_page", req, page)
    r === nothing || return r
    subpages = count(get_descendants(page))
    can_pub_any = user_has_any_page_permission(req.user, ["publish"])
    live_count = count(live(descendant_of(objects(Page), page; inclusive = true)))
    show_subpages = subpages > 0 && can_copy(perms; recursive = true)
    show_publish = can_pub_any && live_count > 0
    errors = Dict{String,Vector{String}}()
    vals = merge(default_copy_form_initial(page, req.user), copy_form_initial(specific(page), req.user))
    nxt = next_url(req)
    if req.method == "POST"
        vals["new_title"] = strip(get(req.POST, "new_title", ""))
        vals["new_slug"] = strip(get(req.POST, "new_slug", ""))
        dest = chosen_page(get(req.POST, "new_parent_page", nothing))
        vals["new_parent_page"] = dest
        vals["copy_subpages"] = show_subpages && !isempty(get(req.POST, "copy_subpages", ""))
        vals["publish_copies"] = show_publish && !isempty(get(req.POST, "publish_copies", ""))
        # (an alias, for those who may publish somewhere: it's always as live as its page, as Wagtail's CopyForm)
        vals["alias"] = can_pub_any && post_bool(get(req.POST, "alias", ""))
        isempty(vals["new_title"]) && (errors["new_title"] = [gettext("This field is required.")])
        if isempty(vals["new_slug"])
            errors["new_slug"] = [gettext("This field is required.")]
        elseif !occursin(r"^[-\w]+$", vals["new_slug"])
            errors["new_slug"] = [gettext("Enter a valid “slug” consisting of Unicode letters, numbers, underscores, or hyphens.")]
        end
        dest = something(dest, parent)
        recursive = vals["copy_subpages"]
        if (vals["publish_copies"] || vals["alias"]) && !can_publish_subpage(page_permissions(dest, req.user))
            errors["new_parent_page"] = [fmt("You do not have permission to publish pages at \"%(page_title)s\"", (page_title = admin_display_title(dest),))]
        end
        if !can_copy_to(perms, dest; recursive = recursive)
            errors["new_parent_page"] = [fmt("You do not have permission to copy to page \"%(page_title)s\"", (page_title = admin_display_title(dest),))]
        end
        if !haskey(errors, "new_slug") && exists(filter(get_children(dest); slug = vals["new_slug"]))
            errors["new_slug"] = [fmt("This slug is already in use within the context of its parent page \"%(parent_page_title)s\"",
                                      (parent_page_title = string(dest),))]
        end
        if recursive && (page.id == dest.id || is_descendant_of(dest, page))
            errors["new_parent_page"] = [gettext("You cannot copy a page into itself when copying subpages")]
        end
        clean_copy_form!(specific(page), vals, errors, req.user)
        if isempty(errors)
            new = if vals["alias"]
                create_alias!(page; recursive = recursive, parent = dest, update_slug = vals["new_slug"], user = req.user,
                              skip_permission_checks = true)
            else
                copy_page!(page; to = dest, recursive = recursive, keep_live = vals["publish_copies"], user = req.user,
                           update_attrs = Dict{Symbol,Any}(:title => vals["new_title"], :slug => vals["new_slug"]))
            end
            if recursive && subpages > 0
                Juango.Messages.success!(req, fmt(subpages == 1 ? "Page '%(page_title)s' and %(subpages_count)s subpage copied." :
                                                         "Page '%(page_title)s' and %(subpages_count)s subpages copied.",
                                         (page_title = admin_display_title(new), subpages_count = subpages)); fail_silently = true)
            else
                Juango.Messages.success!(req, fmt("Page '%(page_title)s' copied.", (page_title = admin_display_title(new),)); fail_silently = true)
            end
            r = run_hook("after_copy_page", req, page, new)
            r === nothing || return r
            return redirect_to(something(nxt, explore_url(get_parent(new))))
        end
    end
    targets = join(model_label.(allowed_parent_page_models(typeof(page))), ",")
    dp = vals["new_parent_page"]
    render_admin(req, "pages/copy.html", fmt("Copy %(title)s", (title = admin_display_title(page),));
                 page = page, errors = errors, values = vals, next = nxt, show_copy_subpages = show_subpages, subpage_count = subpages,
                 show_publish_copies = show_publish, show_alias = can_pub_any, live_count = live_count, breadcrumbs = breadcrumbs(req, page),
                 allow_unicode_slugs = get(settings, :WAGTAIL_ALLOW_UNICODE_SLUGS, true) !== false ? "true" : "false",
                 parent_chooser = SafeString(chooser_html("page", "new_parent_page", dp, gettext("Choose a parent page"); target = targets)))
end

"A checkbox's value as Django's BooleanField reads it: anything but empty, \"false\", \"False\" or \"0\" is checked."
post_bool(v) = !(v in ("", "false", "False", "0"))

"A query string of a dict's pairs (sorted)."
query_string(d) = join((Juango.urlquote(k) * "=" * Juango.urlquote(v) for (k, v) in sort!(collect(d); by = first)), "&")

# --- the page chooser -------------------------------------------------------------------------------------------

"""
The page chooser (Wagtail's `choose_page`): a page's children to browse (from the root, or `?parent=`), or `?q=` to search
titles; `?target_models=app.model,...` says which types may be chosen. Choosing calls the opener's `cmsChooserDone`.
"""
function choose_page_view(req::Request)
    targets = Any[]
    for s in split(get(req.GET, "target_models", ""), ','; keepempty = false)
        a = split(strip(s), '.')
        length(a) == 2 || continue
        T = try page_type_of(a[1], a[2]) catch e; e isa Http404 || rethrow(); nothing end
        T === nothing || push!(targets, T)
    end
    isempty(targets) && push!(targets, Page)
    choosable(p) = any(T -> T === Page || is_subpage_model(specific_class(p), T), targets) &&
                   (p.depth > 1 || get(req.GET, "can_choose_root", "") != "")
    q = strip(get(req.GET, "q", ""))
    parent = chosen_page(get(req.GET, "parent", nothing))
    parent === nothing && (parent = specific(get(objects(Page); depth = 1)))
    qs = isempty(q) ? order_by(child_of(objects(Page), parent), "path") : order_by(search_filter(objects(Page), q; autocomplete = true), "path")
    for f in get_hooks("construct_page_chooser_queryset")             # (Wagtail's: `(pages, request) -> pages`)
        qs = f(qs, req)
    end
    pages = isempty(q) ? collect(qs) : collect(Iterators.take(qs, 50))
    row(p) = Dict{String,Any}("id" => p.id, "title" => admin_display_title(p), "url" => something(page_url(p), ""),
                              "type" => page_type_display_name(p), "status" => status_string(p),
                              "choosable" => choosable(p), "has_children" => p.numchild > 0, "parent_id" => p.depth > 1 ? get_parent(p).id : nothing,
                              "browse_url" => admin_url("choose_page") * "?" * query_string(merge(Dict(k => v for (k, v) in pairs(req.GET) if k in ("target_models", "can_choose_root", "field")),
                                                                                                     Dict("parent" => string(p.id)))))
    render_admin(req, "chooser/browse.html", gettext("Choose a page"); parent_page = parent, parent_row = row(parent), q = q,
                 pages = Any[row(specific(p)) for p in pages], ancestors = Any[row(a) for a in ancestor_of(objects(Page), parent)],
                 field = get(req.GET, "field", ""))
end

"A page type's name for people, as Wagtail's `get_verbose_name()`: \"Simple page\"."
verbose_type_name(@nospecialize(T::Type)) = uppercasefirst(string(modelmeta(T).verbose_name))

# --- the URLs -----------------------------------------------------------------------------------------------------

"""
    cms_admin_urls() -> URL patterns

The editor's URLs, in the "cmsadmin" namespace (`reverse_url("cmsadmin:edit"; page_id = 3)`): include them under a
prefix of your choice, e.g. `path("cms-admin/", include_urls(cms_admin_urls()))`.
"""
function cms_admin_urls()
    v(f) = cms_view(page_routed(f))                # (a page view: routed by its page type's viewset, page_viewsets.jl)
    register_hook_admin_viewsets!()                # (admin_viewsets.jl: the register_admin_viewset hooks' viewsets)
    Juango.include_urls(Any[
        Juango.path("", v(home_view); name = "home"),
        Juango.path("sprite/", cms_view(sprite_view; public = true); name = "sprite"),          # (admin/icons.jl)
        Juango.path("login/", cms_view(Juango.sensitive_post_parameters(login_view); public = true); name = "login"),
        Juango.path("logout/", cms_view(logout_view; public = true); name = "logout"),
        cms_password_reset_urls()...,                   # (account.jl)
        Juango.path("pages/", v(explore_root_view); name = "explore_root"),
        Juango.path("pages/<int:parent_page_id>/", v(explore_view); name = "explore"),
        cms_explorer_admin_urls(v)...,                 # (explorer.jl: the explorer's results, the page search)
        cms_editing_sessions_urls(v)...,               # (editing_sessions.jl: the ping and the release)
        Juango.path("pages/add/<str:app>/<str:model>/<int:parent_page_id>/", v(create_view); name = "add"),
        Juango.path("pages/add/<str:app>/<str:model>/<int:parent_page_id>/preview/", v(preview_on_add_view); name = "preview_on_add"),
        Juango.path("pages/<int:parent_page_id>/add_subpage/", v(add_subpage_view); name = "add_subpage"),
        Juango.path("pages/<int:page_id>/edit/", v(edit_view); name = "edit"),
        Juango.path("pages/<int:page_id>/edit/preview/", v(preview_on_edit_view); name = "preview_on_edit"),
        Juango.path("pages/<int:page_id>/view_draft/", v(view_draft_view); name = "view_draft"),
        Juango.path("pages/<int:page_id>/delete/", v(delete_view); name = "delete"),
        Juango.path("pages/<int:page_id>/usage/", v(page_usage_view); name = "usage"),
        Juango.path("pages/<int:page_id>/unpublish/", v(unpublish_view); name = "unpublish"),
        Juango.path("pages/<int:page_id>/lock/", v(lock_view); name = "lock"),
        Juango.path("pages/<int:page_id>/unlock/", v(unlock_view); name = "unlock"),
        Juango.path("pages/<int:page_id>/move/", v(move_view); name = "move"),
        Juango.path("pages/<int:page_to_move_id>/move/<int:destination_id>/confirm/", v(move_confirm_view); name = "move_confirm"),
        Juango.path("pages/<int:page_to_move_id>/set_position/", v(set_page_position_view); name = "set_page_position"),
        Juango.path("pages/<int:page_id>/copy/", v(copy_view); name = "copy"),
        Juango.path("pages/<int:page_id>/convert_alias/", v(convert_alias_view); name = "convert_alias"),
        Juango.path("pages/<int:page_id>/privacy/", cms_view(Juango.sensitive_post_parameters(page_routed(set_privacy_view))); name = "set_privacy"),
        Juango.path("pages/<int:page_id>/revisions/", v(revisions_index_view); name = "revisions_index"),
        Juango.path("pages/<int:page_id>/revisions/<int:revision_id>/view/", v(revisions_view_view); name = "revisions_view"),
        Juango.path("pages/<int:page_id>/revisions/<int:revision_id>/revert/", v(revisions_revert_view); name = "revisions_revert"),
        cms_history_admin_urls(v)...,                  # (history.jl: history, compare, unschedule, the site history)
        cms_reports_admin_urls(v)...,                  # (reports.jl: locked pages, aging pages, page types usage)
        Juango.path("choose-page/", v(choose_page_view); name = "choose_page"),
        Juango.path("block-preview/", v(Juango.xframe_options_sameorigin(block_preview_view)); name = "block_preview"),   # (block_previews.jl; framed by the picker, as Wagtail's xframe_options_sameorigin_override)
        cms_tag_admin_urls(v)...,                      # (tags.jl: the tag autocomplete)
        cms_image_admin_urls(v)...,
        cms_document_admin_urls(v)...,
        cms_collection_admin_urls(v)...,              # (collections.jl)
        cms_users_admin_urls(v)...,                   # (users.jl)
        cms_redirect_admin_urls(v)...,
        cms_search_promotions_admin_urls(v)...,       # (search_promotions/admin.jl)
        cms_embeds_admin_urls(v)...,                  # (embeds/admin.jl: the embed chooser)
        cms_api_tokens_admin_urls(v)...,              # (api_tokens.jl: the API tokens)
        cms_settings_admin_urls(v)...,
        cms_snippet_admin_urls(v)...,
        cms_bulk_action_urls(v)...,                    # (bulk_actions.jl)
        cms_forms_admin_urls(v)...,
        cms_workflow_admin_urls(v)...,                 # (workflows.jl)
        cms_locale_admin_urls(v)...,
        cms_simple_translation_admin_urls(v)...,
        cms_admin_api_urls()...,                       # (api/admin.jl: the admin API)
        hook_admin_urls()...,                          # (reports.jl: the register_admin_urls hooks' URLs)
    ]; namespace = "cmsadmin", app_name = "cmsadmin")
end
