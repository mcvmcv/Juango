# The editor's privacy and alias views (Wagtail's wagtail.admin.views.page_privacy and pages.convert_alias): the page
# privacy modal (`cmsadmin:set_privacy`, its steps as JSON) and turning an alias into an ordinary page
# (`cmsadmin:convert_alias`).

"`can_set_view_restrictions(perms)`: the user may change the page's privacy (who may publish it, as Wagtail's)."
can_set_view_restrictions(t::PagePermissionTester) = can_publish(t)

"""
    view_restriction_form(choices; data = nothing, restriction = nothing, shared_password = true)

The privacy form (Wagtail's `BaseViewRestrictionForm` and `PageViewRestrictionForm`): the restriction type (one of
`choices`, as radio buttons), the shared password (left out when `shared_password` is false) and the groups (as
checkboxes). The password is required for a password restriction, a group for a groups restriction.
"""
function view_restriction_form(choices; data = nothing, restriction = nothing, shared_password::Bool = true)
    fields = Pair{Symbol,Any}[:restriction_type => Juango.ChoiceField(choices; label = gettext("Visibility"), widget = :radio)]
    shared_password && push!(fields, :password => CharField(max_length = 255, required = false, label = gettext("Shared password"),
        help_text = gettext("Shared passwords should not be used to protect sensitive content. Anyone who has this password will be able to view the content.")))
    push!(fields, :groups => Juango.ModelMultipleChoiceField(objects(Juango.Group); required = false, label = gettext("Groups"),
                                                             widget = :checkboxes))
    initial = restriction === nothing ? Dict{Symbol,Any}(:restriction_type => RESTRICTION_NONE) :
        Dict{Symbol,Any}(:restriction_type => restriction.restriction_type, :password => restriction.password,
                         :groups => collect(order_by(restriction.groups, "id")))
    Juango.Form(fields; data = data, initial = initial, name = "PageViewRestrictionForm", clean = function (f)
        t = get(f.cleaned_data, :restriction_type, nothing)
        if shared_password && t == RESTRICTION_PASSWORD && isempty(something(get(f.cleaned_data, :password, ""), ""))
            Juango.add_error!(f, :password, gettext("This field is required."))
        end
        if t == RESTRICTION_GROUPS && isempty(something(get(f.cleaned_data, :groups, Any[]), Any[]))
            Juango.add_error!(f, :groups, gettext("Please select at least one group."))
        end
    end)
end

"""
The page privacy modal (Wagtail's `SetPrivacyView`): GET gives the form (`{"step": "set_privacy", "html": ...}`), a valid
POST saves the restriction (or removes it, for "none") and answers `{"step": "set_privacy_done", "is_public": ...}`. A
restriction on an ancestor shows as the first choice. A page type with no `private_page_options` says privacy can't be
changed; `WAGTAIL_PRIVATE_PAGE_OPTIONS = Dict("SHARED_PASSWORD" => false)` leaves passwords out.
"""
function set_privacy_view(req::Request; page_id)
    page = admin_page(page_id)
    can_set_view_restrictions(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    # (an ancestor's restriction's page is read for its link only: loaded then, not with every restriction)
    rs = collect(order_by(get_view_restrictions(page), "-page__depth"))
    restriction, on_ancestor = nothing, nothing
    if !isempty(rs)
        if rs[1].page_id == page.id
            restriction = rs[1]
            length(rs) > 1 && (on_ancestor = rs[2])
        else
            on_ancestor = rs[1]
        end
    end
    options = private_page_options(typeof(page))
    shared_password = get(get(settings, :WAGTAIL_PRIVATE_PAGE_OPTIONS, Dict()), "SHARED_PASSWORD", true) !== false
    choices = Any[c for c in RESTRICTION_CHOICES if c.first == RESTRICTION_NONE || (c.first in options && (shared_password || c.first != RESTRICTION_PASSWORD))]
    choices = Any[c.first => gettext(c.second) for c in choices]
    # (a restriction on an ancestor labels the first choice, with a link to it: the template shows it, as choice labels
    # are escaped)
    inherited_label = nothing
    if on_ancestor !== nothing
        a = specific(on_ancestor.page)
        link = "<a href=\"" * Juango.escape_html(admin_url("edit"; page_id = a.id)) * "\">" * Juango.escape_html(admin_display_title(a)) * "</a>"
        inherited_label = SafeString("<span>" * fmt(gettext("Privacy is inherited from the ancestor page - %(ancestor_page)s"), (ancestor_page = link,)) * "</span>")
    end
    form = view_restriction_form(choices; data = req.method == "POST" ? req.POST : nothing, restriction, shared_password)
    if req.method == "POST" && Juango.is_valid(form)
        t = form.cleaned_data[:restriction_type]
        if t == RESTRICTION_NONE
            restriction === nothing || delete!(restriction)
        else
            r = restriction === nothing ? PageViewRestriction(; page_id = page.id) : restriction
            r.restriction_type = t
            haskey(form.cleaned_data, :password) && (r.password = something(form.cleaned_data[:password], ""))
            save!(r)
            Juango.set!(r.groups, collect(something(get(form.cleaned_data, :groups, Any[]), Any[])))
        end
        return Juango.JsonResponse(Dict{String,Any}("step" => "set_privacy_done", "is_public" => t == RESTRICTION_NONE))
    end
    ctx = Dict{String,Any}("form" => form, "object" => page, "action_url" => admin_url("set_privacy"; page_id = page.id),
                           "has_password_field" => shared_password, "inherited_label" => inherited_label)
    isempty(options) && return modal_response(req, "page_privacy/no_privacy.html", ctx)
    modal_response(req, "shared/set_privacy.html", ctx; json_data = Dict{String,Any}("step" => "set_privacy"))
end

"""
Turn an alias into an ordinary page (Wagtail's `ConvertAliasView`): GET asks to confirm, POST converts it (its first
revision is the user's) and goes to its edit page (or `next`). The `before_convert_alias_page` and
`after_convert_alias_page` hooks (req, page) may answer instead. 404 for a page that isn't an alias.
"""
function convert_alias_view(req::Request; page_id)
    page = admin_page(page_id)
    page.alias_of_id === nothing && throw(Http404("This page isn't an alias"))
    can_edit(page_permissions(page, req.user)) || throw(Juango.PermissionDenied())
    r = run_hook("before_convert_alias_page", req, page)
    r === nothing || return r
    nxt = next_url(req)
    if req.method == "POST"
        atomic() do
            convert_alias!(page; user = req.user, skip_permission_checks = true)
        end
        Juango.Messages.success!(req, fmt("Page '%(page_title)s' has been converted into an ordinary page.",
                                          (page_title = admin_display_title(page),)); fail_silently = true)
        r = run_hook("after_convert_alias_page", req, page)
        r === nothing || return r
        return redirect_to(something(nxt, admin_url("edit"; page_id = page.id)))
    end
    render_admin(req, "pages/confirm_convert_alias.html", fmt("Convert alias %(title)s", (title = admin_display_title(page),));
                 page = page, next = nxt, parent_page = get_parent(page), breadcrumbs = breadcrumbs(req, page))
end
