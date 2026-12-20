# --- view restrictions: private pages and collections (Wagtail's BaseViewRestriction, PageViewRestriction,
# CollectionViewRestriction, wagtail.views.authenticate_with_password and the check_view_restrictions hooks) ----------
#
#     create(PageViewRestriction; page = members, restriction_type = "login")      # members' area and below: logged-in users
#     r = create(PageViewRestriction; page = plans, restriction_type = "password", password = "swordfish")
#     r = create(PageViewRestriction; page = staff, restriction_type = "groups"); Juango.add!(r.groups, staff_group)
#     create(CollectionViewRestriction; collection = c, restriction_type = "login")   # documents in c and below
#     public(objects(Page)); not_public(objects(Page)); private(objects(Page))
#
# A restriction holds for its page and everything below it (and for an alias of any of them). Serving such a page asks
# for the password (`WAGTAIL_PASSWORD_REQUIRED_TEMPLATE`, or the page type's `Meta(password_required_template)`; the
# password is remembered in the session) or sends the visitor to log in (`WAGTAIL_FRONTEND_LOGIN_URL`, by default
# `cms_urls()`'s own login page with `WAGTAIL_FRONTEND_LOGIN_TEMPLATE`). Documents in a restricted collection are served
# the same way (`WAGTAILDOCS_PASSWORD_REQUIRED_TEMPLATE`).

const RESTRICTION_NONE = "none"
const RESTRICTION_PASSWORD = "password"
const RESTRICTION_LOGIN = "login"
const RESTRICTION_GROUPS = "groups"
"Wagtail's `BaseViewRestriction.RESTRICTION_CHOICES`."
const RESTRICTION_CHOICES = [RESTRICTION_NONE => "Public", RESTRICTION_PASSWORD => "Private, accessible with a shared password",
                             RESTRICTION_LOGIN => "Private, accessible to any logged-in users",
                             RESTRICTION_GROUPS => "Private, accessible to users in specific groups"]

"What every view restriction has (Wagtail's `BaseViewRestriction`): a type, a shared password and groups."
@abstract_model struct BaseViewRestriction
    restriction_type = CharField(max_length = 20, choices = RESTRICTION_CHOICES)
    password = CharField(max_length = 255, blank = true, default = "", verbose_name = "shared password",
                         help_text = "Shared passwords should not be used to protect sensitive content. Anyone who has this password will be able to view the content.")
    groups = Juango.ManyToManyField(Juango.Group; blank = true, verbose_name = "groups")
end
Base.show(io::IO, r::BaseViewRestriction) = print(io, get(Dict(RESTRICTION_CHOICES), r.restriction_type, r.restriction_type))

"A view restriction on a page and the pages below it (Wagtail's `PageViewRestriction`)."
@model struct PageViewRestriction <: BaseViewRestriction
    page = ForeignKey(Page; on_delete = :CASCADE, related_name = :view_restrictions, verbose_name = "page")
    Meta(table = "cms_pageviewrestriction", app_label = "cms", verbose_name = "page view restriction",
         verbose_name_plural = "page view restrictions")
end

"A view restriction on a collection and those below it: their documents (Wagtail's `CollectionViewRestriction`)."
@model struct CollectionViewRestriction <: BaseViewRestriction
    collection = ForeignKey(Collection; on_delete = :CASCADE, related_name = :view_restrictions, verbose_name = "collection")
    Meta(table = "cms_collectionviewrestriction", app_label = "cms", verbose_name = "collection view restriction",
         verbose_name_plural = "collection view restrictions")
end

"The session key of the restrictions a visitor has given the password of."
passed_view_restrictions_session_key(::PageViewRestriction) = "passed_page_view_restrictions"
passed_view_restrictions_session_key(::CollectionViewRestriction) = "passed_collection_view_restrictions"

"""
    accept_request(restriction, req) -> Bool

Whether the request may see what the restriction covers (Wagtail's `accept_request`): its password given in this
session, a logged-in user, or a user in one of its groups (or a superuser).
"""
function accept_request(r::BaseViewRestriction, req)
    if r.restriction_type == RESTRICTION_PASSWORD
        passed = req.session === nothing ? Any[] : get(req.session, passed_view_restrictions_session_key(r), Any[])
        r.id in passed || return false
    elseif r.restriction_type == RESTRICTION_LOGIN
        Juango.is_authenticated(req.user) || return false
    elseif r.restriction_type == RESTRICTION_GROUPS
        if !is_superuser(req.user)
            mine = Juango.is_authenticated(req.user) ? Set(values_list(req.user.groups, :id; flat = true)) : Set{Any}()
            any(g -> g in mine, values_list(r.groups, :id; flat = true)) || return false
        end
    end
    true
end

"""
    mark_as_passed!(restriction, req)

Remember in the session that the visitor gave the restriction's password (Wagtail's `mark_as_passed`). A session made
for it ends when the browser closes.
"""
function mark_as_passed!(r::BaseViewRestriction, req)
    has_existing_session = haskey(req.COOKIES, string(settings.SESSION_COOKIE_NAME))
    key = passed_view_restrictions_session_key(r)
    passed = collect(Any, get(req.session, key, Any[]))
    if !(r.id in passed)
        push!(passed, r.id)
        req.session[key] = passed
    end
    has_existing_session || Juango.set_expiry!(req.session, 0)
    nothing
end

"""
    get_view_restrictions(page) -> queryset of PageViewRestriction
    get_view_restrictions(collection) -> queryset of CollectionViewRestriction

The restrictions that hold for a page (Wagtail's `Page.get_view_restrictions`): its own and its ancestors', an alias
taking its original's; for a collection, its own and its ancestors'.
"""
function get_view_restrictions(@nospecialize(page))
    ids = Set{Int}()
    function add(p)
        if p.alias_of_id === nothing
            push!(ids, p.id)
        else
            a = first(filter(objects(Page); id = p.alias_of_id))
            a === nothing || add(a)
        end
    end
    add(page)
    for a in ancestor_of(objects(Page), page)
        add(a)
    end
    filter(objects(PageViewRestriction); page_id__in = collect(ids))
end
get_view_restrictions(c::Collection) =
    filter(objects(CollectionViewRestriction);
           collection_id__in = collect(values_list(filter(objects(Collection); path__in = mp_ancestor_paths(c.path)), :id; flat = true)))
mp_ancestor_paths(path) = String[path[1:i*MP_STEPLEN] for i in 1:(length(path) ÷ MP_STEPLEN)]

"`private_q()`: a Q of the pages in a private section (a restricted page or below one); none when there's none (Wagtail's)."
function private_q()
    q = nothing
    for r in select_related(objects(PageViewRestriction), :page)
        qq = descendant_of_q(r.page; inclusive = true)
        q = q === nothing ? qq : q | qq
    end
    q === nothing ? Q(pk__in = Int[]) : q
end
"`public(qs)`: the pages that aren't in a private section (Wagtail's `.public()`)."
public(qs) = exclude(pages_of(qs), private_q())
"`not_public(qs)`, `private(qs)`: the pages in a private section."
not_public(qs) = filter(pages_of(qs), private_q())
private(qs) = filter(pages_of(qs), private_q())

"""
    private_page_options(T) -> Vector{String}

The kinds of restriction editors may give a page of type `T` (Wagtail's `private_page_options`): `Meta(private_page_options
= [...])`, by default `["password", "groups", "login"]`. None means its privacy can't be changed.
"""
private_page_options(@nospecialize(T)) = String[string(x) for x in page_option(T, :private_page_options, ["password", "groups", "login"])]

"""
    get_default_privacy_setting(page, req) -> Dict

The restriction a page made in the editor starts with (Wagtail's `get_default_privacy_setting`): `Dict("type" =>
"none")` by default; give a page type a method for `"login"`, `"password"` (with `"password"`) or `"groups"` (with
`"groups"`).
"""
get_default_privacy_setting(@nospecialize(page), req) = Dict{String,Any}("type" => RESTRICTION_NONE)

"Give a new page its type's default restriction (Wagtail's CreateView.set_default_privacy_setting)."
function set_default_privacy_setting!(@nospecialize(page), req)
    d = get_default_privacy_setting(page, req)
    t = get(d, "type", nothing)
    if t == RESTRICTION_NONE
    elseif t == RESTRICTION_LOGIN
        create(PageViewRestriction; page_id = page.id, restriction_type = RESTRICTION_LOGIN)
    elseif t == RESTRICTION_PASSWORD
        create(PageViewRestriction; page_id = page.id, restriction_type = RESTRICTION_PASSWORD, password = d["password"])
    elseif t == RESTRICTION_GROUPS
        r = create(PageViewRestriction; page_id = page.id, restriction_type = RESTRICTION_GROUPS)
        Juango.set!(r.groups, collect(d["groups"]))
    else
        throw(ArgumentError("Invalid privacy setting $(repr(t))"))
    end
    nothing
end

"Copy a page's own restrictions to its copy or alias, unless `dest` (where it went) has restrictions already (Wagtail's)."
function copy_page_view_restrictions!(@nospecialize(src), @nospecialize(copy_), dest)
    dest === nothing || !exists(get_view_restrictions(dest)) || return nothing
    for r in filter(objects(PageViewRestriction); page_id = src.id)
        c = create(PageViewRestriction; page_id = copy_.id, restriction_type = r.restriction_type, password = r.password)
        Juango.set!(c.groups, collect(r.groups))
    end
    nothing
end

# --- the password form, and serving restricted pages and documents ------------------------------------------------

"""
    PasswordViewRestrictionForm(restriction; data = nothing, initial = Dict())

The form asking for a restriction's password (Wagtail's): `password`, and the hidden `return_url` to go back to.
"""
function PasswordViewRestrictionForm(restriction; data = nothing, initial = Dict{Symbol,Any}())
    Juango.Form(Pair{Symbol,Any}[:password => CharField(max_length = nothing, label = gettext("Password"), widget = :password),
                                 :return_url => CharField(max_length = nothing, widget = :hidden)];
                data = data, initial = initial, name = "PasswordViewRestrictionForm",
                clean = function (f)
                    pw = get(f.cleaned_data, :password, nothing)
                    if pw !== nothing && !Juango.constant_time_compare(string(pw), string(restriction.password))
                        delete!(f.cleaned_data, :password)
                        Juango.add_error!(f, :password, gettext("The password you have entered is not correct. Please try again."))
                    end
                end)
end

"Where restricted pages send visitors to log in: `WAGTAIL_FRONTEND_LOGIN_URL`, else `cms_urls()`'s login page (else LOGIN_URL)."
function frontend_login_url()
    u = get(settings, :WAGTAIL_FRONTEND_LOGIN_URL, nothing)
    u === nothing || return u
    try
        reverse_url("cms_login")
    catch e
        e isa NoReverseMatch || rethrow()
        settings.LOGIN_URL
    end
end
"Wagtail's `require_wagtail_login`: the login page, with this page as `next`."
require_frontend_login(req) = Juango.redirect_to_login(req, frontend_login_url())

"The template asking for a page's password: its type's `Meta(password_required_template)`, else WAGTAIL_PASSWORD_REQUIRED_TEMPLATE."
password_required_template(@nospecialize(page)) =
    something(page_option(typeof(page), :password_required_template, nothing),
              get(settings, :WAGTAIL_PASSWORD_REQUIRED_TEMPLATE, "cms/password_required.html"))

"""
    serve_password_required_response(page, req, form, action_url)

The page asking for a restriction's password (Wagtail's): its `password_required_template` with the page's context,
`form` and `action_url` (where the form is posted). A page type may give its own method.
"""
function serve_password_required_response(@nospecialize(page), req, form, action_url)
    ctx = get_context(page, req)
    ctx["form"] = form
    ctx["action_url"] = action_url
    TemplateResponse(req, password_required_template(page), ctx)
end

"""
    check_view_restrictions(page, req) -> response or nothing

Wagtail's check_view_restrictions hook: the password page or the login redirect (not to be cached) for a restriction
the request doesn't pass, else nothing.
"""
function check_view_restrictions(@nospecialize(page), req)
    for r in get_view_restrictions(page)
        accept_request(r, req) && continue
        if r.restriction_type == RESTRICTION_PASSWORD
            form = PasswordViewRestrictionForm(r; initial = Dict{Symbol,Any}(:return_url => Juango.full_path(req)))
            action_url = reverse_url("cms_authenticate_with_password"; page_view_restriction_id = r.id, page_id = page.id)
            return Juango.add_never_cache_headers!(Juango.to_response(serve_password_required_response(page, req, form, action_url)))
        elseif r.restriction_type in (RESTRICTION_LOGIN, RESTRICTION_GROUPS)
            return Juango.add_never_cache_headers!(require_frontend_login(req))
        end
    end
    nothing
end

"""
    view_restrictions_on_serve(next) -> serve function

The `on_serve_page` hook that checks a page's view restrictions (Wagtail's `check_view_restrictions`, registered by
JuangoCMS): the page is served by `next` unless its restrictions stop the request, and a restricted page's response
isn't to be cached.
"""
function view_restrictions_on_serve(next)
    function serve_restricted(page, req, args, kwargs)
        restricted = exists(get_view_restrictions(page))
        if restricted
            r = check_view_restrictions(page, req)
            r === nothing || return r
        end
        resp = next(page, req, args, kwargs)
        restricted ? Juango.add_never_cache_headers!(Juango.to_response(resp)) : resp
    end
end

"The URL to go to after a password, when it's safe (else LOGIN_REDIRECT_URL)."
function safe_return_url(req, url)
    Juango.url_has_allowed_host_and_scheme(url, [Juango.get_host(req)]; require_https = Juango.is_secure(req)) ? url :
        Juango.resolve_login_url(settings.LOGIN_REDIRECT_URL)
end

"""
    authenticate_with_password_view(req; page_view_restriction_id, page_id)

`cms_urls()`'s `_util/authenticate_with_password/<restriction>/<page>/` (Wagtail's `authenticate_with_password`): the
password form's target. The right password is remembered and the visitor sent to `return_url`.
"""
function authenticate_with_password_view(req::Request; page_view_restriction_id, page_id)
    r = first(filter(objects(PageViewRestriction); id = page_view_restriction_id))
    r === nothing && throw(Http404("No view restriction with id $page_view_restriction_id"))
    p = first(filter(objects(Page); id = page_id))
    p === nothing && throw(Http404("No page with id $page_id"))
    page = specific(p)
    if req.method == "POST"
        form = PasswordViewRestrictionForm(r; data = req.POST)
        if Juango.is_valid(form)
            return_url = safe_return_url(req, string(form.cleaned_data[:return_url]))
            mark_as_passed!(r, req)
            return Juango.HttpResponseRedirect(return_url)
        end
    else
        form = PasswordViewRestrictionForm(r)
    end
    action_url = reverse_url("cms_authenticate_with_password"; page_view_restriction_id = r.id, page_id = page.id)
    serve_password_required_response(page, req, form, action_url)
end

"`cms_urls()`'s `_util/login/`: a login page for visitors to private pages (`WAGTAIL_FRONTEND_LOGIN_TEMPLATE`, default \"cms/login.html\")."
frontend_login_view(req::Request; kw...) =
    Juango.LoginView(template = get(settings, :WAGTAIL_FRONTEND_LOGIN_TEMPLATE, "cms/login.html"))(req)

# (documents in restricted collections: Wagtail's wagtail.documents check_view_restrictions hook and its view)
"The document's collection restrictions' answer: the password page or the login redirect, else nothing."
function check_document_view_restrictions(@nospecialize(doc), req)
    for r in get_view_restrictions(doc.collection)
        accept_request(r, req) && continue
        if r.restriction_type == RESTRICTION_PASSWORD
            form = PasswordViewRestrictionForm(r; initial = Dict{Symbol,Any}(:return_url => Juango.full_path(req)))
            action_url = reverse_url("wagtaildocs_authenticate_with_password"; restriction_id = r.id)
            return Juango.add_never_cache_headers!(Juango.to_response(document_password_required_response(req, form, action_url)))
        elseif r.restriction_type in (RESTRICTION_LOGIN, RESTRICTION_GROUPS)
            return require_frontend_login(req)
        end
    end
    nothing
end
document_password_required_response(req, form, action_url) =
    TemplateResponse(req, get(settings, :WAGTAILDOCS_PASSWORD_REQUIRED_TEMPLATE, "cms/documents/password_required.html"),
                     Dict{String,Any}("form" => form, "action_url" => action_url))

"`document_serve_urls()`'s `authenticate_with_password/<restriction>/`: the password form of a restricted collection's documents."
function document_authenticate_with_password_view(req::Request; restriction_id)
    r = first(filter(objects(CollectionViewRestriction); id = restriction_id))
    r === nothing && throw(Http404("No view restriction with id $restriction_id"))
    if req.method == "POST"
        form = PasswordViewRestrictionForm(r; data = req.POST)
        if Juango.is_valid(form)
            return_url = safe_return_url(req, string(form.cleaned_data[:return_url]))
            mark_as_passed!(r, req)
            return Juango.HttpResponseRedirect(return_url)
        end
    else
        form = PasswordViewRestrictionForm(r)
    end
    document_password_required_response(req, form, reverse_url("wagtaildocs_authenticate_with_password"; restriction_id = r.id))
end
