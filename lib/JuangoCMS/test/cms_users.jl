# Users and groups in the editor (src/admin/users.jl, #415), with Wagtail's own tests ported:
# wagtail/users/tests/test_admin_views.py (the users index, create, edit and delete views; the groups index, create, edit
# and delete views with their permissions table and permission panels: page permissions, collection-management, image and
# document permissions per collection), and the admin URL finders for users and groups. Wagtail's test classes are the
# testsets, their test methods comments. The site settings' panel is tested in cms_settings_admin.jl
# (TestPermissionConfiguration), the users' bulk actions in cms_users_bulk_actions.jl (#431). Left out, each noted where
# it would be:
# - the search area's filter links, and a listing button with a template of its own (Wagtail's Button.template_name);
# - custom user models (customuser.CustomUser, emailuser.EmailUser) and the GroupViewSet/UserViewSet classes: JuangoCMS's
#   views are functions, customised with WAGTAIL_USER_CREATION_FORM, WAGTAIL_USER_EDIT_FORM, WAGTAIL_USER_CUSTOM_FIELDS
#   and WAGTAIL_GROUP_FORM (tested in their place);
# - the number of queries (Django's own counts) and Wagtail's static files (page-chooser.js, bulk-actions.js).
# julia --project=test lib/JuangoCMS/test/cms_users.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- helpers (all named us_: test files share one process) -------------------------------------------------------------

us_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"Django's assertRedirects (without fetching the target)."
us_redirects(r, url) = r.status == 302 && Juango.getheader(r, "Location") == url
us_home() = us_url("home")
us_html(r) = text(r)
us_breadcrumbs(r) = [(b["url"], b["title"]) for b in r.context["breadcrumbs"]]
us_perm(T, code) = get(objects(Juango.Permission); content_type = get_for_model(T), codename = code)
us_page_perm(code) = us_perm(Page, code)
us_reload(u) = get(objects(Juango.get_user_model()); id = u.id)
us_errors(form, k) = get(form.errors, k, String[])
"The listing's row of a user (from its <tr> to its </tr>)."
function al_row(html, id)
    i = findfirst("data-object-id=\"$id\"", html)
    i === nothing && return ""
    s = findprev("<tr", html, first(i)); e = findnext("</tr>", html, first(i))
    html[first(s):last(e)]
end
"The links of a row's dropdown menus, in order."
al_dropdown_links(row) = [m.captures[1] for m in eachmatch(r"<a href=\"([^\"]*)\"", join(m.captures[1] for m in eachmatch(r"<div class=\"w-dropdown__content\">(.*?)</div>"s, row)))]
"The texts of the cells of the main table's body (Wagtail's soup.select(\"main table td\"))."
al_tds(html) = [strip(replace(m.captures[1], r"<[^>]+>" => "")) for m in eachmatch(r"<td[^>]*>(.*?)</td>"s, html[something(findfirst("<tbody", html), 1:1)[1]:end])]
"A user of these tests (named us-...: deleted after each block), with `password`."
function us_user(name; password = "password", superuser::Bool = false, kw...)
    u = Juango.create_user(name, occursin('@', name) ? name : name * "@email.com", password; kw...)
    superuser && (u.is_superuser = true; u.is_staff = true; save!(u))
    u
end
"Wagtail's TestCase with the fixture (or without: `fixture = false`); no password validators, as Wagtail's test settings."
function us_block(f; kw...)
    # (Wagtail's tests start with an empty users table; other test files sharing the process leave theirs, which
    # would fill the paginated index's first page, so they go first)
    us_clear_other_users()
    cms_block(; AUTH_PASSWORD_VALIDATORS = Any[], kw...) do
        try
            f()
        finally
            delete!(filter(objects(Juango.User); username__startswith = "us-"))
        end
    end
end
function us_clear_other_users()
    us = objects(Juango.User)
    delete!(filter(through(Juango.User, :user_permissions); user__in = us))
    delete!(filter(through(Juango.User, :groups); user__in = us))
    delete!(us)
end
"Wagtail's register_hook: answers \"Overridden!\" after checking its arguments."
struct UsHook
    check::Any
end
(h::UsHook)(args...) = (h.check(args...); HttpResponse("Overridden!"))
const US_GROUP_POST_DEFAULTS = Dict{String,Any}(
    "page_permissions-TOTAL_FORMS" => "0", "page_permissions-MAX_NUM_FORMS" => "1000", "page_permissions-INITIAL_FORMS" => "0",
    "collection_permissions-TOTAL_FORMS" => "0", "collection_permissions-MAX_NUM_FORMS" => "1000", "collection_permissions-INITIAL_FORMS" => "0",
    "document_permissions-TOTAL_FORMS" => "0", "document_permissions-MAX_NUM_FORMS" => "1000", "document_permissions-INITIAL_FORMS" => "0",
    "image_permissions-TOTAL_FORMS" => "0", "image_permissions-MAX_NUM_FORMS" => "1000", "image_permissions-INITIAL_FORMS" => "0")
us_group_post(c, url, data) = post(c, url, merge(US_GROUP_POST_DEFAULTS, Dict{String,Any}(string(k) => v for (k, v) in data)))
"The ids of the permissions the register_permissions hooks give."
us_registered_ids() = sort!(Int[p.id for p in JuangoCMS.registered_permissions()])
"An <input> with all these attributes (in any order) in `html`."
function us_has_input(html, attrs...)
    for m in eachmatch(r"<input[^>]*>", html)
        all(a -> occursin(a, m.match), attrs) && return true
    end
    false
end
"The panel of a page's HTML with this id (up to its </section>)."
function us_section(html, id)
    i = findfirst("id=\"$id\"", html)
    i === nothing && return nothing
    s = findprev("<section", html, first(i))
    e = findnext("</section>", html, first(i))
    html[first(s):last(e)]
end
"A permission for the custom permissions column (on the Workflow model, registered with a hook), deleted after."
function us_with_custom_permission(f)
    perm = create(Juango.Permission; content_type = get_for_model(Workflow), codename = "frobnicate_workflow", name = "Can frobnicate workflow")
    try
        with_hook("register_permissions", () -> filter(objects(Juango.Permission); id = perm.id)) do
            f(perm)
        end
    finally
        delete!(filter(objects(Juango.Permission); id = perm.id))
    end
end

# --- TestUserIndexView, TestUserIndexResultsView -----------------------------------------------------------------------

@testset "TestUserIndexView" begin
    us_block() do
        test_user = us_user("us-testuser"; first_name = "First Name", last_name = "Last Name")
        c = Client(); me = cms_login(c)
        get_(params = Dict()) = get(c, us_url("wagtailusers_users:index"); data = params)
        # test_simple
        r = get_()
        @test r.status == 200
        @test "cms/admin/users/users/index.html" in r.templates
        @test occursin("us-testuser", us_html(r))
        @test occursin("Add a user", us_html(r))
        @test us_breadcrumbs(r) == [("", "Users")]
        # (test_allows_negative_ids: left out, a user's key isn't chosen by the test)
        # test_search
        r = get_(Dict("q" => "Hello"))
        @test r.status == 200 && r.context["query_string"] == "Hello"
        @test Juango.display_value(r.context["search_form"]["q"]) == "Hello"
        # test_search_query_one_field
        r = get_(Dict("q" => "first name"))
        @test r.status == 200 && test_user.id in [u.id for u in r.context["users"]]
        # (test_search_query_with_search_backend, test_search_and_filter_by_group: CustomUser only)
        # test_search_query_multiple_fields
        @test test_user.id in [u.id for u in get_(Dict("q" => "first nam")).context["users"]]
        @test test_user.id in [u.id for u in get_(Dict("q" => "last na")).context["users"]]
        # test_pagination
        for p in ("0", "1", "-1", "9999", "Not a page")
            @test get_(Dict("p" => p)).status == 200
        end
        # test_ordering
        for (param, fields) in ("name" => ["last_name", "first_name"], "-name" => ["-last_name", "-first_name"], "username" => ["username"],
                                "-username" => ["-username"], "is_superuser" => ["is_superuser"], "-is_superuser" => ["-is_superuser"],
                                "is_active" => ["is_active"], "-is_active" => ["-is_active"], "last_login" => ["last_login"], "-last_login" => ["-last_login"])
            @test get_(Dict("ordering" => param)).context["order_fields"] == fields
        end
        # test_filters (the fixture's users are left out of the listing's expected users)
        ids(r) = Set(u.id for u in r.context["object_list"] if u.id in (test_user.id, me.id))
        @test ids(get_()) == Set([test_user.id, me.id])
        @test ids(get_(Dict("is_superuser" => "True"))) == Set([me.id])
        @test ids(get_(Dict("is_superuser" => "False"))) == Set([test_user.id])
        test_user.is_active = false; save!(test_user)
        @test ids(get_(Dict("is_active" => "True"))) == Set([me.id])
        @test ids(get_(Dict("is_active" => "False"))) == Set([test_user.id])
        me.last_login = Juango.Dates.now(); save!(me)        # (Django's login sets it)
        today = Juango.Dates.Date(me.last_login)
        @test ids(get_(Dict("last_login_from" => string(today)))) == Set([me.id])
        @test ids(get_(Dict("last_login_from" => string(today + Juango.Dates.Day(1))))) == Set()
        @test ids(get_(Dict("last_login_to" => string(today)))) == Set([me.id])
        @test ids(get_(Dict("last_login_to" => string(today - Juango.Dates.Day(1))))) == Set()
        musicians = create(Juango.Group; name = "cmstest Musicians")
        songwriters = create(Juango.Group; name = "cmstest Songwriters")
        Juango.add!(test_user.groups, musicians)
        Juango.add!(me.groups, songwriters)
        @test Set(u.id for u in get_(Dict("group" => string(musicians.id))).context["object_list"]) == Set([test_user.id])
        @test Set(u.id for u in get_(Dict("group" => [string(musicians.id), string(songwriters.id)])).context["object_list"]) == Set([test_user.id, me.id])
        # (test_num_queries: left out)
        # test_default_buttons (the dropdown's links in the rows of the two users: no delete link for the current user)
        h = us_html(get_())
        @test al_dropdown_links(al_row(h, me.id)) == [us_url("wagtailusers_users:edit"; pk = me.id), us_url("wagtailusers_users:copy"; pk = me.id)]
        @test al_dropdown_links(al_row(h, test_user.id)) == [us_url("wagtailusers_users:edit"; pk = test_user.id), us_url("wagtailusers_users:copy"; pk = test_user.id),
                                                            us_url("wagtailusers_users:delete"; pk = test_user.id)]
        # test_buttons_hook (its CustomButton: a Button with a template of its own and the context it adds)
        function al_buttons_hook(user, request_user)
            @test request_user.id == me.id
            Any[ListingButton("Enhance profile", "/goes/to/a/url/$(user.id)"; priority = 30),       # (a top-level button)
                JuangoCMS.Button("Show profile", "/goes/to/a/url/$(user.id)"; priority = 20),        # (inside the default dropdown)
                JuangoCMS.Button("Impersonate", "/impersonate/$(user.id)"; priority = 30, icon_name = "user",
                                 template_name = "tests/custom_button.html", context = Dict("user_pk" => user.id)),
                ButtonWithDropdown(; label = "Moar pls!", buttons = Any[ListingButton("Alrighty", "/cheers"; priority = 10)],
                                   attrs = Dict("data-foo" => "bar"))]
        end
        r = with_hook(() -> get_(), "register_user_listing_buttons", al_buttons_hook)
        @test r.status == 200
        row = al_row(us_html(r), test_user.id)
        profile_url = "/goes/to/a/url/$(test_user.id)"
        @test count("href=\"$profile_url\"", row) == 2
        i1 = findfirst("<li><a href=\"$profile_url\" class=\"button button-small button-secondary\">Enhance profile</a></li>", row)
        i2 = findfirst("<a href=\"$profile_url\">Show profile</a>", row)
        @test i1 !== nothing && i2 !== nothing && first(i1) < first(i2)
        @test occursin(r"<li><div data-controller=\"w-dropdown\"[^>]*><button[^>]*>More</button><div class=\"w-dropdown__content\">(<a [^>]*>[^<]*</a>)*<a href=\"/goes/to/a/url/\d+\">Show profile", row)
        @test count("<li><div data-controller=\"w-dropdown\"", row) == 2         # Default "More" button and the custom "Moar pls!" button
        @test findfirst(">More</button>", row) !== nothing && first(findfirst(">More</button>", row)) < first(findfirst(">Moar pls!</button>", row))
        @test occursin("<div data-controller=\"w-dropdown\" data-foo=\"bar\"><button type=\"button\" class=\"button button-small button-secondary\">Moar pls!</button>" *
                       "<div class=\"w-dropdown__content\"><a href=\"/cheers\">Alrighty</a></div></div>", row)
        @test !occursin(r"w-dropdown__content\">[^/]*<div data-controller=\"w-dropdown\"", row)       # (no nested dropdown)
        # (the dropdown's buttons have no classes; the custom button's template: a form in the default dropdown)
        @test occursin("<a href=\"$profile_url\">Show profile</a>", row)
        m = match(r"<form action=\"/impersonate/(\d+)\" method=\"post\">(.*?)</form>"s, row)
        @test m !== nothing && m.captures[1] == string(test_user.id)
        @test occursin("<input type=\"hidden\" name=\"user_pk\" value=\"$(test_user.id)\">", m.captures[2])
        @test occursin("name=\"csrfmiddlewaretoken\"", m.captures[2])
        @test occursin(r"<button type=\"submit\"[^>]*><svg class=\"icon icon-user\"[^>]*><use href=\"#icon-user\"></use></svg>Impersonate</button>", m.captures[2])
        more = first(findfirst(">More</button>", row))
        @test more < first(findfirst("<form action=\"/impersonate/", row)) < first(findfirst(">Moar pls!</button>", row))
        # test_bulk_action_rendered ('next' is added by the footer's form, not the buttons)
        r = get_()
        bulk = [m.match for m in eachmatch(r"<button[^>]*data-bulk-action-button[^>]*>", us_html(r))]
        @test !isempty(bulk)
        @test all(b -> !occursin("next=", b), bulk)
        @test any(b -> occursin(us_url("wagtail_bulk_action"; app_label = "auth", model_name = "user", action = "delete"), b), bulk)
    end
end

@testset "TestUserIndexResultsView" begin
    us_block() do
        us_user("us-testuser"; first_name = "First Name", last_name = "Last Name")
        c = Client(); cms_login(c)
        # test_simple
        r = get(c, us_url("wagtailusers_users:index_results"))
        @test r.status == 200
        @test "cms/admin/generic/index_results.html" in r.templates && !("cms/admin/base.html" in r.templates)
        @test occursin("us-testuser", us_html(r))
    end
end

# --- TestUserCreateView ------------------------------------------------------------------------------------------------

@testset "TestUserCreateView" begin
    us_block() do
        c = Client(); cms_login(c)
        post_data = Dict{String,Any}("username" => "us-testuser", "email" => "test@user.com", "first_name" => "Test", "last_name" => "User",
                                     "password1" => "password", "password2" => "password")
        add = us_url("wagtailusers_users:add")
        created() = filter(objects(Juango.User); email = "test@user.com")
        # test_simple
        r = get(c, add)
        @test r.status == 200 && "cms/admin/users/users/create.html" in r.templates
        @test occursin("Password", us_html(r)) && occursin("Password confirmation", us_html(r))
        @test us_breadcrumbs(r) == [("/admin/users/", "Users"), ("", "New: User")]
        # test_create
        r = post(c, add, post_data)
        @test us_redirects(r, us_url("wagtailusers_users:index"))
        @test count(created()) == 1
        @test "User 'us-testuser' created." in cms_messages(c, r)
        delete!(created())
        # test_create_with_whitespaced_password
        d = merge(post_data, Dict("username" => "us-testuser2", "email" => "test@user2.com",
                                  "password1" => "  whitespaced_password  ", "password2" => "  whitespaced_password  "))
        post(c, add, d)
        @test Juango.check_password(get(objects(Juango.User); username = "us-testuser2"), "  whitespaced_password  ")
        # test_create_with_password_mismatch
        r = post(c, add, merge(post_data, Dict("password1" => "password1", "password2" => "password2")))
        @test r.status == 200 && "cms/admin/users/users/create.html" in r.templates
        @test !isempty(us_errors(r.context["form"], :password2))
        @test count(created()) == 0
        # test_create_with_password_validation
        override_settings(; AUTH_PASSWORD_VALIDATORS = Any[Juango.UserAttributeSimilarityValidator()]) do
            r = post(c, add, merge(post_data, Dict("first_name" => "Example", "last_name" => "Name",
                                                   "password1" => "example name", "password2" => "example name")))
            @test r.status == 200 && "cms/admin/users/users/create.html" in r.templates
            # (the error's code is password_too_similar: its message)
            @test any(e -> occursin("too similar", e), us_errors(r.context["form"], :password2))
            @test count(created()) == 0
        end
        # test_create_with_missing_password
        r = post(c, add, merge(post_data, Dict("password1" => "", "password2" => "")))
        @test r.status == 200 && "cms/admin/users/users/create.html" in r.templates
        @test !isempty(us_errors(r.context["form"], :password1))
        @test count(created()) == 0
        override_settings(; WAGTAILUSERS_PASSWORD_REQUIRED = false) do
            # test_password_fields_exist_when_not_required
            r = get(c, add)
            @test r.status == 200 && occursin("Password", us_html(r)) && occursin("Password confirmation", us_html(r))
            # test_create_with_password_not_required
            r = post(c, add, merge(post_data, Dict("password1" => "", "password2" => "")))
            @test us_redirects(r, us_url("wagtailusers_users:index"))
            @test count(created()) == 1 && first(created()).password == ""
            delete!(created())
            # test_optional_password_is_still_validated
            r = post(c, add, merge(post_data, Dict("password1" => "banana", "password2" => "kumquat")))
            @test r.status == 200 && !isempty(us_errors(r.context["form"], :password2))
            @test count(created()) == 0
            # test_password_still_accepted_when_optional
            r = post(c, add, merge(post_data, Dict("password1" => "banana", "password2" => "banana")))
            @test us_redirects(r, us_url("wagtailusers_users:index"))
            @test count(created()) == 1 && Juango.check_password(first(created()), "banana")
            delete!(created())
        end
        override_settings(; WAGTAILUSERS_PASSWORD_ENABLED = false) do
            # test_password_fields_not_shown_when_disabled
            r = get(c, add)
            @test r.status == 200 && !occursin("Password", us_html(r))
            # test_password_fields_ignored_when_disabled
            r = post(c, add, merge(post_data, Dict("password1" => "banana", "password2" => "kumquat")))
            @test us_redirects(r, us_url("wagtailusers_users:index"))
            @test count(created()) == 1 && first(created()).password == ""
            delete!(created())
        end
        # test_before_create_user_hook, test_before_create_user_hook_post
        with_hook("before_create_user", UsHook(req -> @test req isa Juango.Request)) do
            r = get(c, add)
            @test r.status == 200 && text(r) == "Overridden!"
            r = post(c, add, post_data)
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test count(created()) == 0
        # test_after_create_user_hook
        with_hook("after_create_user", UsHook((req, u) -> @test req isa Juango.Request && u isa Juango.get_user_model())) do
            r = post(c, add, post_data)
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test count(created()) == 1
    end
end

# --- TestUserDeleteView, TestUserDeleteViewForNonSuperuser -------------------------------------------------------------

@testset "TestUserDeleteView" begin
    us_block() do
        test_user = us_user("us-testuser")
        superuser = us_user("us-testsuperuser"; superuser = true)
        c = Client(); me = cms_login(c)
        del(u) = us_url("wagtailusers_users:delete"; pk = u.id)
        # test_simple
        r = get(c, del(test_user))
        @test r.status == 200 && "cms/admin/users/users/confirm_delete.html" in r.templates
        @test occursin("<form action=\"$(del(test_user))\"", us_html(r))
        # test_before_delete_user_hook, test_before_delete_user_hook_post
        with_hook("before_delete_user", UsHook((req, u) -> @test req isa Juango.Request && u.id == test_user.id)) do
            r = get(c, del(test_user))
            @test r.status == 200 && text(r) == "Overridden!"
            r = post(c, del(test_user))
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test exists(filter(objects(Juango.User); id = test_user.id))
        # test_user_cannot_delete_self
        r = get(c, del(me))
        @test us_redirects(r, us_home())
        @test exists(filter(objects(Juango.User); id = me.id))
        # test_user_can_delete_other_superuser
        r = get(c, del(superuser))
        @test r.status == 200 && "cms/admin/users/users/confirm_delete.html" in r.templates
        r = post(c, del(superuser))
        @test us_redirects(r, us_url("wagtailusers_users:index"))
        @test !exists(filter(objects(Juango.User); email = "us-testsuperuser@email.com"))
        # test_after_delete_user_hook
        with_hook("after_delete_user", UsHook((req, u) -> @test req isa Juango.Request && u.email == test_user.email)) do
            r = post(c, del(test_user))
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test !exists(filter(objects(Juango.User); email = "us-testuser@email.com"))
        # test_delete
        test_user = us_user("us-testuser")
        r = post(c, del(test_user))
        @test us_redirects(r, us_url("wagtailusers_users:index"))
        @test !exists(filter(objects(Juango.User); email = "us-testuser@email.com"))
        @test "User 'us-testuser' deleted." in cms_messages(c, r)
        # test_delete_get_with_protected_reference
        protected = us_user("us-protected")
        ri_capture(() -> create(CT.VariousOnDeleteModel; text = "Undeletable", protected_user = protected))
        r = get(c, del(protected))
        @test r.status == 200
        h = us_html(r)
        usage = us_url("wagtailusers_users:usage"; pk = protected.id) * "?describe_on_delete=1"
        @test occursin("<a href=\"$usage\">This user is referenced 1 time.</a>", h)
        @test occursin("One or more references to this user prevent it from being deleted.", h)
        @test !occursin("type=\"submit\"", h[findfirst("id=\"content\"", h)[1]:end])
        # test_delete_post_with_protected_reference
        r = post(c, del(protected))
        @test us_redirects(r, us_home())
        @test "Sorry, you do not have permission to access this area." in cms_messages(c, r)
        @test exists(filter(objects(Juango.User); id = protected.id))
        delete!(objects(CT.VariousOnDeleteModel))
    end
end

@testset "TestUserDeleteViewForNonSuperuser" begin
    us_block() do
        test_user = us_user("us-testuser")
        deleter = us_user("us-deleter")
        g = create(Juango.Group; name = "cmstest User deleters")
        Juango.add!(g.permissions, get(objects(Juango.Permission); codename = "access_admin"))
        Juango.add!(g.permissions, us_perm(Juango.User, "delete_user"))
        Juango.add!(deleter.groups, g)
        superuser = us_user("us-superuser"; superuser = true)
        c = Client(); force_login!(c, deleter)
        del(u) = us_url("wagtailusers_users:delete"; pk = u.id)
        # test_simple
        r = get(c, del(test_user))
        @test r.status == 200 && "cms/admin/users/users/confirm_delete.html" in r.templates
        # test_user_cannot_delete_self
        r = post(c, del(deleter))
        @test us_redirects(r, us_home()) && exists(filter(objects(Juango.User); id = deleter.id))
        # test_user_cannot_delete_superuser
        r = post(c, del(superuser))
        @test us_redirects(r, us_home()) && exists(filter(objects(Juango.User); id = superuser.id))
        # test_delete
        r = post(c, del(test_user))
        @test us_redirects(r, us_url("wagtailusers_users:index"))
        @test !exists(filter(objects(Juango.User); email = "us-testuser@email.com"))
    end
end

# --- TestUserEditView, TestUserEditViewForNonSuperuser -----------------------------------------------------------------

@testset "TestUserEditView" begin
    us_block() do
        test_user = us_user("us-testuser"; first_name = "Original", last_name = "User")
        post_data = Dict{String,Any}("username" => "us-testuser", "email" => "test@user.com", "first_name" => "Edited", "last_name" => "User",
                                     "password1" => "newpassword", "password2" => "newpassword", "is_active" => "on")
        c = Client(); me = cms_login(c)
        edit(u = test_user) = us_url("wagtailusers_users:edit"; pk = u.id)
        index = us_url("wagtailusers_users:index")
        reset!() = (u = us_reload(test_user); u.first_name = "Original"; u.is_active = true; u.is_superuser = false;
                    Juango.set_password!(u, "password"); save!(u))
        # test_simple
        r = get(c, edit())
        @test r.status == 200 && "cms/admin/users/users/edit.html" in r.templates
        @test occursin("Password", us_html(r)) && occursin("Password confirmation", us_html(r))
        @test us_breadcrumbs(r) == [("/admin/users/", "Users"), ("", "Original User")]
        @test occursin("action=\"$(edit())\"", us_html(r))
        @test get_edit_url(AdminURLFinder(me), test_user) == edit()
        # (the header's history link)
        @test occursin(Regex("<div class=\"w-slim-header\"><a href=\"" * us_url("wagtailusers_users:history"; pk = test_user.id) * "\""), us_html(r))
        # test_nonexistent_redirect
        @test get(c, us_url("wagtailusers_users:edit"; pk = 100000)).status == 404
        # test_simple_post
        r = post(c, edit(), post_data)
        @test us_redirects(r, index)
        u = us_reload(test_user)
        @test u.first_name == "Edited" && Juango.check_password(u, "newpassword")
        @test "User 'us-testuser' updated." in cms_messages(c, r)
        @test occursin("Edited User", us_html(get(c, edit())))
        # (the status side panel's last update: left out)
        reset!()
        # test_password_optional
        r = post(c, edit(), merge(post_data, Dict("password1" => "", "password2" => "")))
        @test us_redirects(r, index)
        u = us_reload(test_user)
        @test u.first_name == "Edited" && Juango.check_password(u, "password")
        reset!()
        # test_passwords_match
        r = post(c, edit(), merge(post_data, Dict("password1" => "banana", "password2" => "kumquat")))
        @test r.status == 200 && "cms/admin/users/users/edit.html" in r.templates
        @test !isempty(us_errors(r.context["form"], :password2))
        u = us_reload(test_user)
        @test u.first_name == "Original" && Juango.check_password(u, "password")
        # test_edit_with_password_validation
        override_settings(; AUTH_PASSWORD_VALIDATORS = Any[Juango.UserAttributeSimilarityValidator()]) do
            r = post(c, edit(), merge(post_data, Dict("first_name" => "Edited", "last_name" => "Name",
                                                      "password1" => "edited name", "password2" => "edited name")))
            @test r.status == 200 && "cms/admin/users/users/edit.html" in r.templates
            @test any(e -> occursin("too similar", e), us_errors(r.context["form"], :password2))
            u = us_reload(test_user)
            @test u.first_name == "Original" && Juango.check_password(u, "password")
        end
        # test_edit_and_deactivate
        r = post(c, edit(), Dict(k => v for (k, v) in post_data if k != "is_active"))
        @test us_redirects(r, index)
        u = us_reload(test_user)
        @test u.first_name == "Edited" && u.is_superuser === false && u.is_active === false
        reset!()
        # test_edit_and_make_superuser
        r = post(c, edit(), merge(post_data, Dict("is_superuser" => "on")))
        @test us_redirects(r, index)
        u = us_reload(test_user)
        @test u.is_superuser === true && u.is_active === true
        reset!()
        # test_edit_self
        r = post(c, edit(me), Dict("username" => "test@email.com", "email" => "test@email.com", "first_name" => "Edited Myself",
                                   "last_name" => "User", "is_active" => "on", "is_superuser" => "on"))
        @test us_redirects(r, index)
        u = us_reload(me)
        @test u.first_name == "Edited Myself" && u.is_superuser === true && u.is_active === true
        # test_editing_own_password_does_not_log_out
        r = post(c, edit(me), Dict("username" => "test@email.com", "email" => "test@email.com", "first_name" => "Edited Myself",
                                   "last_name" => "User", "password1" => "c0rrecth0rse", "password2" => "c0rrecth0rse",
                                   "is_active" => "on", "is_superuser" => "on"))
        @test us_redirects(r, index)
        @test us_reload(me).first_name == "Edited Myself"
        @test get(c, index).status == 200
        # test_cannot_demote_self
        r = post(c, edit(me), Dict("username" => "test@email.com", "email" => "test@email.com", "first_name" => "Edited Myself",
                                   "last_name" => "User"))
        @test us_redirects(r, index)
        u = us_reload(me)
        @test u.first_name == "Edited Myself" && u.is_superuser === true && u.is_active === true
        # test_edit_validation_error
        r = post(c, edit(), Dict("username" => "", "email" => "test@user.com", "first_name" => "Teset", "last_name" => "User",
                                 "password1" => "password", "password2" => "password"))
        @test r.status == 200
        override_settings(; WAGTAILUSERS_PASSWORD_ENABLED = false) do
            # test_password_fields_not_shown_when_disabled
            r = get(c, edit())
            @test r.status == 200 && "cms/admin/users/users/edit.html" in r.templates && !occursin("Password", us_html(r))
            # test_password_fields_ignored_when_disabled
            r = post(c, edit(), merge(post_data, Dict("password1" => "banana", "password2" => "kumquat")))
            @test us_redirects(r, index)
            u = us_reload(test_user)
            @test u.first_name == "Edited" && Juango.check_password(u, "password")
        end
        reset!()
        # test_before_edit_user_hook, test_before_edit_user_hook_post
        with_hook("before_edit_user", UsHook((req, u) -> @test req isa Juango.Request && u.id == test_user.id)) do
            r = get(c, edit())
            @test r.status == 200 && text(r) == "Overridden!"
            r = post(c, edit(), post_data)
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test us_reload(test_user).first_name == "Original"
        # test_after_edit_user_hook_post
        with_hook("after_edit_user", UsHook((req, u) -> @test req isa Juango.Request && u.id == test_user.id)) do
            r = post(c, edit(), post_data)
            @test r.status == 200 && text(r) == "Overridden!"
        end
        @test us_reload(test_user).first_name == "Edited"
    end
end

@testset "TestUserEditViewForNonSuperuser" begin
    us_block() do
        editor = us_user("us-editor")
        g = create(Juango.Group; name = "cmstest User editors")
        Juango.add!(g.permissions, get(objects(Juango.Permission); codename = "access_admin"))
        Juango.add!(g.permissions, us_perm(Juango.User, "change_user"))
        Juango.add!(editor.groups, g)
        c = Client(); force_login!(c, editor)
        # test_user_cannot_escalate_privileges
        r = post(c, us_url("wagtailusers_users:edit"; pk = editor.id),
                 Dict("username" => "us-editor", "email" => "editor@email.com", "first_name" => "Escalating", "last_name" => "User",
                      "password1" => "", "password2" => "", "groups" => [string(g.id)], "is_superuser" => "on", "is_active" => "on"))
        @test us_redirects(r, us_url("wagtailusers_users:index"))
        u = us_reload(editor)
        @test exists(filter(u.groups; name = "cmstest User editors"))
        @test u.first_name == "Escalating"
        @test u.is_superuser === false
    end
end
# --- TestUserCopyView, TestUserProfileCreation, TestUserHistoryView, TestUserUsageView ----------------------------------

@testset "TestUserCopyView" begin
    us_block() do
        test_user = us_user("us-testuser"; first_name = "Original", last_name = "User")
        c = Client(); me = cms_login(c)
        url = us_url("wagtailusers_users:copy"; pk = test_user.id)
        me.is_superuser = false; save!(me)
        Juango.add!(me.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
        # test_without_permission
        r = get(c, url)
        @test us_redirects(r, us_home())
        # test_with_minimal_permission (the form filled in, the passwords empty)
        Juango.add!(me.user_permissions, us_perm(Juango.User, "add_user"), us_perm(Juango.User, "view_user"))
        r = get(c, url)
        @test r.status == 200
        h = us_html(r)
        @test us_has_input(h, "name=\"first_name\"", "value=\"Original\"")
        @test us_has_input(h, "name=\"last_name\"", "value=\"User\"")
        @test us_has_input(h, "name=\"password1\"") && !us_has_input(h, "name=\"password1\"", "value=")
        @test us_has_input(h, "name=\"password2\"") && !us_has_input(h, "name=\"password2\"", "value=")
    end
end

@testset "TestUserProfileCreation" begin
    us_block() do
        test_user = us_user("us-testuser")
        # test_user_created_without_profile
        @test count(filter(objects(UserProfile); user_id = test_user.id)) == 0
        # test_user_profile_created_when_method_called
        @test get_user_profile(test_user) isa UserProfile
        @test count(filter(objects(UserProfile); user_id = test_user.id)) == 1
        # (test_avatar_empty_on_profile_creation: cms_account.jl, with the avatar)
    end
end

@testset "TestUserHistoryView" begin
    us_block() do
        test_user = us_user("us-testuser"; first_name = "Original", last_name = "User")
        c = Client(); me = cms_login(c)
        # test_simple
        log_action(test_user, "wagtail.create"; user = me)
        log_action(test_user, "wagtail.edit"; user = me)
        r = get(c, us_url("wagtailusers_users:history"; pk = test_user.id))
        @test r.status == 200
        @test occursin("Created", us_html(r)) && occursin("Edited", us_html(r))
        # (its results view, as the filters reload it)
        r = get(c, us_url("wagtailusers_users:history_results"; pk = test_user.id))
        @test r.status == 200 && occursin("Edited", us_html(r)) && !("cms/admin/base.html" in r.templates)
        # (the edit page's status side panel: the last update and the history and usage links)
        h = us_html(get(c, us_url("wagtailusers_users:edit"; pk = test_user.id)))
        @test occursin("Last updated Just now by test@email.com", h)
        @test occursin("<a href=\"" * us_url("wagtailusers_users:usage"; pk = test_user.id) * "\">Used 0 times</a>", h)
    end
end

@testset "TestUserUsageView" begin
    us_block() do
        test_user = us_user("us-testuser"; first_name = "Original", last_name = "User")
        c = Client(); cms_login(c)
        url = us_url("wagtailusers_users:usage"; pk = test_user.id)
        referrer = ri_capture(() -> create(CT.VariousOnDeleteModel; text = "Undeletable", protected_user = test_user))
        try
            # test_simple
            r = get(c, url)
            @test r.status == 200 && "cms/admin/shared/usage.html" in r.templates
            @test al_tds(us_html(r)) == ["(Private various on delete model)", uppercasefirst(string(Juango.modelmeta(CT.VariousOnDeleteModel).verbose_name)), "Protected user"]
            # test_describe_on_delete
            r = get(c, url * "?describe_on_delete=1")
            @test al_tds(us_html(r)) == ["(Private various on delete model)", uppercasefirst(string(Juango.modelmeta(CT.VariousOnDeleteModel).verbose_name)),
                                         "Protected user: prevents deletion"]
            # (the edit page's usage count)
            @test occursin(">Used 1 time</a>", us_html(get(c, us_url("wagtailusers_users:edit"; pk = test_user.id))))
        finally
            delete!(objects(CT.VariousOnDeleteModel))
        end
    end
end

@testset "Custom user forms (WAGTAIL_USER_CREATION_FORM, WAGTAIL_USER_EDIT_FORM, WAGTAIL_USER_CUSTOM_FIELDS)" begin
    us_block() do
        c = Client(); cms_login(c)
        # (a custom field of the user model on the editor's own form)
        override_settings(; WAGTAIL_USER_CUSTOM_FIELDS = [:is_staff]) do
            r = get(c, us_url("wagtailusers_users:add"))
            @test us_has_input(us_html(r), "name=\"is_staff\"")
            r = post(c, us_url("wagtailusers_users:add"), Dict("username" => "us-staff", "email" => "staff@example.com", "first_name" => "S",
                                                              "last_name" => "T", "password1" => "password", "password2" => "password", "is_staff" => "on"))
            @test us_redirects(r, us_url("wagtailusers_users:index"))
            @test get(objects(Juango.User); username = "us-staff").is_staff === true
        end
        # (custom forms: the creation form asks for a nickname it keeps as the first name, the edit form only the email)
        function al_creation_form(; data = nothing, files = nothing, instance = nothing, editing_self = false)
            Juango.Form(Pair{Symbol,Any}[:username => CharField(max_length = 150), :email => Juango.EmailField(),
                                         :nickname => CharField(max_length = 30), :password1 => CharField(required = false),
                                         :password2 => CharField(required = false)];
                        data, name = "CustomUserCreationForm", clean = f -> (haskey(f.cleaned_data, :nickname) && (f.cleaned_data[:first_name] = f.cleaned_data[:nickname])))
        end
        function al_edit_form(; data = nothing, files = nothing, instance = nothing, editing_self = false)
            Juango.Form(Pair{Symbol,Any}[:email => Juango.EmailField()]; data, initial = Dict{Symbol,Any}(:email => instance.email), name = "CustomUserEditForm")
        end
        override_settings(; WAGTAIL_USER_CREATION_FORM = al_creation_form, WAGTAIL_USER_EDIT_FORM = al_edit_form) do
            r = get(c, us_url("wagtailusers_users:add"))
            @test r.status == 200 && us_has_input(us_html(r), "name=\"nickname\"") && !us_has_input(us_html(r), "name=\"last_name\"")
            r = post(c, us_url("wagtailusers_users:add"), Dict("username" => "us-custom", "email" => "custom@example.com", "nickname" => "Nick",
                                                              "password1" => "secret", "password2" => "secret"))
            @test us_redirects(r, us_url("wagtailusers_users:index"))
            u = get(objects(Juango.User); username = "us-custom")
            @test u.first_name == "Nick" && Juango.check_password(u, "secret")
            r = get(c, us_url("wagtailusers_users:edit"; pk = u.id))
            @test us_has_input(us_html(r), "name=\"email\"", "value=\"custom@example.com\"") && !us_has_input(us_html(r), "name=\"username\"")
            r = post(c, us_url("wagtailusers_users:edit"; pk = u.id), Dict("email" => "changed@example.com"))
            @test us_redirects(r, us_url("wagtailusers_users:index"))
            u = us_reload(u)
            @test u.email == "changed@example.com" && u.first_name == "Nick" && Juango.check_password(u, "secret")
        end
    end
end

# --- TestGroupIndexView, TestGroupIndexResultsView ---------------------------------------------------------------------

@testset "TestGroupIndexView" begin
    us_block() do
        c = Client(); cms_login(c)
        index = us_url("wagtailusers_groups:index")
        # test_simple
        r = get(c, index)
        @test r.status == 200
        @test "cms/admin/users/groups/index.html" in r.templates && "cms/admin/generic/index.html" in r.templates
        @test occursin("Add a group", us_html(r))
        @test us_breadcrumbs(r) == [("", "Groups")]
        # test_search
        r = get(c, index; data = Dict("q" => "Hello"))
        @test r.status == 200 && Juango.display_value(r.context["search_form"]["q"]) == "Hello"
        # test_default_ordering (the fixture's groups, and one that would sort after them)
        create(Juango.Group; name = "cmstest Photographers")
        names = [g.name for g in get(c, index).context["object_list"]]
        # (ordered by name in the database's collation)
        @test "cmstest Photographers" in names && names == [g.name for g in order_by(objects(Juango.Group), "name")]
    end
end

@testset "TestGroupIndexResultsView" begin
    us_block() do
        c = Client(); cms_login(c)
        # test_simple
        r = get(c, us_url("wagtailusers_groups:index_results"))
        @test r.status == 200 && "cms/admin/generic/index_results.html" in r.templates && !("cms/admin/base.html" in r.templates)
        # test_search
        r = get(c, us_url("wagtailusers_groups:index_results"); data = Dict("q" => "Hello"))
        @test r.status == 200 && Juango.display_value(r.context["search_form"]["q"]) == "Hello"
    end
end

# --- TestGroupCreateView -----------------------------------------------------------------------------------------------

@testset "TestGroupCreateView" begin
    us_block() do
        c = Client(); cms_login(c)
        add_doc = us_perm(Document, "add_document")
        change_doc = us_perm(Document, "change_document")
        add = us_url("wagtailusers_groups:add")
        index = us_url("wagtailusers_groups:index")
        root_page = get(objects(Page); depth = 1)
        root_collection = get(objects(Collection); depth = 1)
        new_group() = get(objects(Juango.Group); name = "cmstest test group")
        # test_simple
        r = get(c, add)
        @test r.status == 200 && "cms/admin/users/groups/create.html" in r.templates
        @test us_breadcrumbs(r) == [("/admin/groups/", "Groups"), ("", "New: Group")]
        @test occursin("page-chooser", us_html(r))            # (Wagtail: page-chooser.js)
        # (test_num_queries: left out)
        # test_create_group
        r = us_group_post(c, add, Dict("name" => "cmstest test group"))
        @test us_redirects(r, index)
        @test count(filter(objects(Juango.Group); name = "cmstest test group")) == 1
        @test "Group 'cmstest test group' created." in cms_messages(c, r)
        delete!(new_group())
        # test_group_create_adding_permissions
        r = us_group_post(c, add, Dict("name" => "cmstest test group", "page_permissions-0-page" => string(root_page.id),
                                       "page_permissions-0-permissions" => ["change_page", "publish_page"], "page_permissions-TOTAL_FORMS" => "1",
                                       "document_permissions-0-collection" => string(root_collection.id),
                                       "document_permissions-0-permissions" => [string(add_doc.id)], "document_permissions-TOTAL_FORMS" => "1"))
        @test us_redirects(r, index)
        g = new_group()
        @test count(filter(objects(GroupPagePermission); group_id = g.id)) == 2
        @test count(filter(objects(GroupCollectionPermission); group_id = g.id, permission_id = add_doc.id)) == 1
        delete!(g)
        # test_duplicate_page_permissions_error
        r = us_group_post(c, add, Dict("name" => "cmstest test group", "page_permissions-0-page" => string(root_page.id),
                                       "page_permissions-0-permissions" => ["publish_page"], "page_permissions-1-page" => string(root_page.id),
                                       "page_permissions-1-permissions" => ["change_page"], "page_permissions-TOTAL_FORMS" => "2"))
        @test r.status == 200
        @test !isempty(JuangoCMS.panel_non_form_errors(r.context["permission_panels"][1]))
        @test "You cannot have multiple permission records for the same page." in JuangoCMS.panel_non_form_errors(r.context["permission_panels"][1])
        # test_duplicate_document_permissions_error
        r = us_group_post(c, add, Dict("name" => "cmstest test group", "document_permissions-0-collection" => string(root_collection.id),
                                       "document_permissions-0-permissions" => [string(add_doc.id)],
                                       "document_permissions-1-collection" => string(root_collection.id),
                                       "document_permissions-1-permissions" => [string(change_doc.id)], "document_permissions-TOTAL_FORMS" => "2"))
        @test r.status == 200
        @test any(p -> !isempty(JuangoCMS.panel_non_form_errors(p)), r.context["permission_panels"])
        @test !exists(filter(objects(Juango.Group); name = "cmstest test group"))
        # test_can_submit_blank_permission_form
        r = us_group_post(c, add, Dict("name" => "cmstest test group", "page_permissions-0-page" => "", "page_permissions-TOTAL_FORMS" => "1",
                                       "document_permissions-0-collection" => "", "document_permissions-TOTAL_FORMS" => "1"))
        @test us_redirects(r, index)
        g = new_group()
        @test count(filter(objects(GroupPagePermission); group_id = g.id)) == 0
        @test count(filter(objects(GroupCollectionPermission); group_id = g.id, permission_id = add_doc.id)) == 0
        delete!(g)
        # test_custom_permissions_hidden (the column is there only when a registered permission isn't add, change or delete)
        r = get(c, add)
        @test occursin(">Custom permissions<", us_html(r)) == any(row -> !isempty(row["custom"]), r.context["object_perms"])
        us_with_custom_permission() do perm
            r = get(c, add)
            html = us_html(r)
            # test_custom_permissions_shown
            @test occursin(">Custom permissions<", html)
            # test_strip_model_name_from_custom_permissions (the model's name left out of the label)
            @test occursin("Can frobnicate</label>", html) && !occursin("Can frobnicate workflow", html)
            # test_permission_with_same_action (the model's own change permission in its column, the custom one in a fieldset)
            main = us_perm(Workflow, "change_workflow")
            sec = us_section(html, "object-permissions-section")
            @test occursin(Regex("<td><input[^>]*value=\"$(main.id)\""), sec)
            @test occursin(Regex("<fieldset[^>]*>(?:(?!</fieldset>).)*value=\"$(perm.id)\"", "s"), sec)
            @test !occursin(Regex("<td><input[^>]*value=\"$(perm.id)\""), sec)
        end
        # test_show_mixin_permissions (the publish, lock and unlock permissions registered, in the custom column as "Can publish"...)
        sec = us_section(us_html(get(c, add)), "object-permissions-section")
        @test !any(h -> occursin("<th>$h</th>", sec), ("Publish", "Lock", "Unlock"))
        for p in JuangoCMS.registered_permissions(), action in ("publish", "lock", "unlock")
            startswith(p.codename, action * "_") || continue
            @test occursin(Regex("<label><input[^>]*value=\"$(p.id)\"[^>]*> Can $action</label>"), sec)
        end
        # test_custom_other_permissions_with_wagtail_admin_content_type
        roadmap = create(Juango.Permission; content_type = get(objects(Juango.Permission); codename = "access_admin").content_type,
                         codename = "roadmap_sync", name = "Can sync roadmap items from GitHub")
        try
            with_hook("register_permissions", () -> filter(objects(Juango.Permission); codename = "roadmap_sync")) do
                html = us_html(get(c, add))
                other = us_section(html, "other-permissions-section")
                @test other !== nothing
                @test occursin("value=\"$(roadmap.id)\"", other)
                @test occursin("<label for=\"id_permissions_$(roadmap.id)\">Can sync roadmap items from GitHub</label>", other)
            end
        finally
            delete!(roadmap)
        end
        # test_formset_data_attributes
        html = us_html(get(c, add))
        for (id, prefix) in (("page-permissions-section", "page_permissions"), ("collection-management-permissions-section", "collection_permissions"))
            panel = us_section(html, id)
            @test occursin("data-controller=\"w-formset\"", panel)
            @test us_has_input(panel, "id=\"id_$prefix-TOTAL_FORMS\"", "data-w-formset-target=\"totalFormsInput\"")
            @test occursin(Regex("<template[^>]*data-w-formset-target=\"template\""), panel)
            @test occursin(Regex("<tbody[^>]*data-w-formset-target=\"forms\""), panel)
        end
    end
end

# --- TestGroupEditView -------------------------------------------------------------------------------------------------

@testset "TestGroupEditView" begin
    us_block() do
        test_group = create(Juango.Group; name = "cmstest test group")
        root_page = get(objects(Page); depth = 1)
        home_page = get(objects(Page); id = 2)
        create(GroupPagePermission; group = test_group, page = root_page, permission = us_page_perm("add_page"))
        reg = us_registered_ids()
        existing = get(objects(Juango.Permission); id = reg[1])
        another = get(objects(Juango.Permission); id = reg[2])
        Juango.add!(test_group.permissions, existing)
        root_collection = get(objects(Collection); depth = 1)
        evil = Juango.add_child!(root_collection, Collection(; name = "Evil plans"))
        add_doc = us_perm(Document, "add_document")
        change_doc = us_perm(Document, "change_document")
        create(GroupCollectionPermission; group = test_group, collection = evil, permission = add_doc)
        c = Client(); me = cms_login(c)
        edit = us_url("wagtailusers_groups:edit"; pk = test_group.id)
        index = us_url("wagtailusers_groups:index")
        defaults = Dict{String,Any}("name" => "cmstest test group", "permissions" => [string(existing.id)],
            "page_permissions-TOTAL_FORMS" => "1", "page_permissions-MAX_NUM_FORMS" => "1000", "page_permissions-INITIAL_FORMS" => "1",
            "page_permissions-0-page" => string(root_page.id), "page_permissions-0-permissions" => ["add_page"],
            "document_permissions-TOTAL_FORMS" => "1", "document_permissions-MAX_NUM_FORMS" => "1000", "document_permissions-INITIAL_FORMS" => "1",
            "document_permissions-0-collection" => string(evil.id), "document_permissions-0-permissions" => [string(add_doc.id)],
            "image_permissions-TOTAL_FORMS" => "0", "image_permissions-MAX_NUM_FORMS" => "1000", "image_permissions-INITIAL_FORMS" => "0",
            "collection_permissions-TOTAL_FORMS" => "0", "collection_permissions-MAX_NUM_FORMS" => "1000", "collection_permissions-INITIAL_FORMS" => "0")
        post_(data = Dict()) = post(c, edit, merge(defaults, Dict{String,Any}(data)))
        page_perms() = count(filter(objects(GroupPagePermission); group_id = test_group.id))
        doc_perms() = count(filter(objects(GroupCollectionPermission); group_id = test_group.id, permission__content_type = get_for_model(Document).id))
        group_perm_ids() = sort!(Int[p.id for p in get(objects(Juango.Group); id = test_group.id).permissions])
        "Back to the setUp's state."
        function reset!()
            g = get(objects(Juango.Group); id = test_group.id)
            g.name = "cmstest test group"; save!(g)
            Juango.set!(g.permissions, [existing])
            delete!(filter(objects(GroupPagePermission); group_id = g.id))
            create(GroupPagePermission; group = g, page = root_page, permission = us_page_perm("add_page"))
            delete!(filter(objects(GroupCollectionPermission); group_id = g.id))
            create(GroupCollectionPermission; group = g, collection = evil, permission = add_doc)
        end
        # test_simple
        r = get(c, edit)
        @test r.status == 200 && "cms/admin/users/groups/edit.html" in r.templates
        @test us_breadcrumbs(r) == [("/admin/groups/", "Groups"), ("", "cmstest test group")]
        @test occursin("page-chooser", us_html(r))
        @test get_edit_url(AdminURLFinder(me), test_group) == "/admin/groups/edit/$(test_group.id)/"
        # (the header's history link: left out, no history view for groups; test_num_queries: left out)
        # test_nonexistent_group_redirect
        @test get(c, us_url("wagtailusers_groups:edit"; pk = 100000)).status == 404
        # test_group_edit
        r = post_(Dict("name" => "cmstest test group edited"))
        @test us_redirects(r, index)
        @test get(objects(Juango.Group); id = test_group.id).name == "cmstest test group edited"
        @test "Group 'cmstest test group edited' updated." in cms_messages(c, r)
        @test occursin("cmstest test group edited", us_html(get(c, edit)))
        # (the status side panel: left out)
        reset!()
        # test_group_edit_validation_error
        r = post_(Dict("name" => ""))
        @test r.status == 200
        # test_group_edit_adding_page_permissions_same_page
        @test page_perms() == 1
        r = post_(Dict("page_permissions-0-permissions" => ["add_page", "publish_page", "change_page"]))
        @test us_redirects(r, index)
        @test page_perms() == 3
        reset!()
        # test_group_edit_adding_document_permissions_same_collection
        @test doc_perms() == 1
        r = post_(Dict("document_permissions-0-permissions" => [string(add_doc.id), string(change_doc.id)]))
        @test us_redirects(r, index)
        @test doc_perms() == 2
        reset!()
        # test_group_edit_adding_document_permissions_different_collection
        r = post_(Dict("document_permissions-TOTAL_FORMS" => "2", "document_permissions-1-collection" => string(root_collection.id),
                       "document_permissions-1-permissions" => [string(add_doc.id), string(change_doc.id)]))
        @test us_redirects(r, index)
        @test doc_perms() == 3
        reset!()
        # test_group_edit_deleting_page_permissions
        r = post_(Dict("page_permissions-0-DELETE" => "1"))
        @test us_redirects(r, index)
        @test page_perms() == 0
        reset!()
        # test_group_edit_deleting_document_permissions
        r = post_(Dict("document_permissions-0-DELETE" => "1"))
        @test us_redirects(r, index)
        @test doc_perms() == 0
        reset!()
        # test_group_edit_loads_with_django_permissions_shown
        @test us_has_input(us_html(get(c, edit)), "name=\"permissions\"", "type=\"checkbox\"", "value=\"$(existing.id)\"", " checked")
        # test_group_edit_displays_collection_nesting (one document permission and the three panels' empty forms)
        Juango.add_child!(get(objects(Collection); id = evil.id), Collection(; name = "Eviler Plans"))
        @test count(">&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler Plans", us_html(get(c, edit))) == 4
        # test_group_edit_loads_with_page_permissions_shown (a choice's value is its key as text, in Juango)
        @test page_perms() == 1
        fs = get(c, edit).context["permission_panels"][1].formset
        @test Juango.initial_form_count(fs) == 1
        @test Juango.display_value(fs.forms[1]["page"]) == string(root_page.id)
        @test Juango.display_value(fs.forms[1]["permissions"]) == ["add_page"]
        create(GroupPagePermission; group = test_group, page = root_page, permission = us_page_perm("change_page"))
        @test page_perms() == 2
        fs = get(c, edit).context["permission_panels"][1].formset
        @test Juango.initial_form_count(fs) == 1 && length(fs.forms) == 1
        @test Juango.display_value(fs.forms[1]["page"]) == string(root_page.id)
        @test Set(Juango.display_value(fs.forms[1]["permissions"])) == Set(["add_page", "change_page"])
        create(GroupPagePermission; group = test_group, page = home_page, permission = us_page_perm("change_page"))
        @test page_perms() == 3
        fs = get(c, edit).context["permission_panels"][1].formset
        @test Juango.initial_form_count(fs) == 2
        @test Juango.display_value(fs.forms[1]["page"]) == string(root_page.id)
        @test Set(Juango.display_value(fs.forms[1]["permissions"])) == Set(["add_page", "change_page"])
        @test Juango.display_value(fs.forms[2]["page"]) == string(home_page.id)
        @test Juango.display_value(fs.forms[2]["permissions"]) == ["change_page"]
        reset!()
        # test_duplicate_page_permissions_error
        r = post_(Dict("page_permissions-1-page" => string(root_page.id), "page_permissions-1-permissions" => ["change_page"],
                       "page_permissions-TOTAL_FORMS" => "2"))
        @test r.status == 200 && !isempty(JuangoCMS.panel_non_form_errors(r.context["permission_panels"][1]))
        # test_duplicate_document_permissions_error
        r = post_(Dict("document_permissions-1-collection" => string(evil.id), "document_permissions-1-permissions" => [string(change_doc.id)],
                       "document_permissions-TOTAL_FORMS" => "2"))
        @test r.status == 200 && any(p -> !isempty(JuangoCMS.panel_non_form_errors(p)), r.context["permission_panels"])
        # test_group_add_registered_django_permissions
        @test length(group_perm_ids()) == 1
        r = post_(Dict("permissions" => [string(existing.id), string(another.id)]))
        @test us_redirects(r, index)
        @test length(group_perm_ids()) == 2
        reset!()
        # test_group_retains_non_registered_permissions_when_editing
        non_registered = first(order_by(exclude(objects(Juango.Permission); id__in = reg), "id"))
        Juango.add!(test_group.permissions, non_registered)
        original = group_perm_ids()
        post_()
        @test group_perm_ids() == original && length(original) == 2
        # test_group_retains_non_registered_permissions_when_adding
        post_(Dict("permissions" => [string(existing.id), string(another.id)]))
        @test length(group_perm_ids()) == 3 && non_registered.id in group_perm_ids()
        # test_group_retains_non_registered_permissions_when_deleting
        post_(Dict("permissions" => String[]))
        @test group_perm_ids() == [non_registered.id]
        reset!()
        # test_is_custom_permission_checked (a permission of the custom permissions column, given to the group)
        us_with_custom_permission() do perm
            Juango.add!(test_group.permissions, perm)
            @test us_has_input(us_html(get(c, edit)), "name=\"permissions\"", " checked", "value=\"$(perm.id)\"", "data-action=\"w-bulk#toggle\"",
                               "data-w-bulk-group-param=\"custom\"", "data-w-bulk-target=\"item\"")
        end
        # test_group_edit_loads_with_django_permissions_in_order (registered orders first, then by app label and model)
        "Each row's model (Wagtail's object_position): its first permission's content type."
        function objpos(r)
            out = Tuple{String,String}[]
            for row in r.context["object_perms"]
                ps = Any[row[a]["perm"] for a in ("add", "change", "delete") if haskey(row, a)]
                append!(ps, Any[x["perm"] for x in row["custom"]])
                push!(out, (ps[1].content_type.app_label, ps[1].content_type.model))
            end
            out
        end
        try
            register_permission_order("cms.workflow"; order = 100)
            register_permission_order("cms.cmstask"; order = 110)
            pos = objpos(get(c, edit))
            @test pos[1] == ("cms", "workflow") && pos[2] == ("cms", "cmstask")
            register_permission_order("cms.cmstask"; order = 90)
            pos = objpos(get(c, edit))
            @test pos[1] == ("cms", "cmstask") && pos[2] == ("cms", "workflow")
            @test pos[3:end] == sort(pos[3:end])
        finally
            delete!(JuangoCMS.PERMISSION_ORDER, "cms.workflow"); delete!(JuangoCMS.PERMISSION_ORDER, "cms.cmstask")
        end
        # test_data_attributes_for_bulk_selection
        html = us_html(get(c, edit))
        table = match(r"<table class=\"listing\" data-controller=\"w-bulk\">.*?</table>"s, html).match
        @test count(r"<th><input[^>]*data-w-bulk-target=\"all\"", table) == 1
        @test occursin("<th><input type=\"checkbox\" data-action=\"w-bulk#toggleAll\"", table)
        @test count(r"<td><input[^>]*data-w-bulk-target=\"all\" data-w-bulk-group-param=\"add\"", table) == 1
        items = [m.match for m in eachmatch(r"<input[^>]*data-w-bulk-target=\"item\" data-w-bulk-group-param=\"add\"[^>]*>", table)]
        @test length(items) >= 4 && occursin("data-action=\"w-bulk#toggle\"", items[1])   # (Wagtail's test app registers 30)
        # test_formset_data_attributes
        panel = us_section(html, "page-permissions-section")
        @test occursin("data-controller=\"w-formset\"", panel)
        @test us_has_input(panel, "id=\"id_page_permissions-TOTAL_FORMS\"", "data-w-formset-target=\"totalFormsInput\"")
        @test occursin(Regex("<template[^>]*data-w-formset-target=\"template\""), panel)
        @test occursin(Regex("<tbody[^>]*data-w-formset-target=\"forms\""), panel)
        @test occursin(Regex("<tbody[^>]*>\\s*<tr[^>]*data-w-formset-target=\"child\""), panel)
        @test us_has_input(panel, "id=\"id_page_permissions-0-DELETE\"", "data-w-formset-target=\"deleteInput\"")
        panel = us_section(html, "collection-management-permissions-section")
        @test occursin("data-controller=\"w-formset\"", panel)
        @test us_has_input(panel, "id=\"id_collection_permissions-TOTAL_FORMS\"", "data-w-formset-target=\"totalFormsInput\"")
        @test occursin(Regex("<template[^>]*data-w-formset-target=\"template\""), panel)
        @test occursin(Regex("<tbody[^>]*data-w-formset-target=\"forms\""), panel)
    end
end

@testset "Group delete view" begin
    us_block() do
        g = create(Juango.Group; name = "cmstest doomed")
        c = Client(); cms_login(c)
        r = get(c, us_url("wagtailusers_groups:delete"; pk = g.id))
        @test r.status == 200 && "cms/admin/users/groups/confirm_delete.html" in r.templates
        r = post(c, us_url("wagtailusers_groups:delete"; pk = g.id))
        @test us_redirects(r, us_url("wagtailusers_groups:index"))
        @test !exists(filter(objects(Juango.Group); id = g.id))
        @test "Group 'cmstest doomed' deleted." in cms_messages(c, r)
    end
end
# --- TestGroupHistoryView, TestGroupViewSet (WAGTAIL_GROUP_FORM), TestUserViewSet ---------------------------------------

@testset "TestGroupHistoryView" begin
    us_block() do
        test_group = create(Juango.Group; name = "cmstest test group")
        c = Client(); me = cms_login(c)
        # test_simple
        log_action(test_group, "wagtail.create"; user = me)
        log_action(test_group, "wagtail.edit"; user = me)
        r = get(c, us_url("wagtailusers_groups:history"; pk = test_group.id))
        @test r.status == 200
        @test occursin("Created", us_html(r)) && occursin("Edited", us_html(r))
        # (TestGroupEditView.test_simple's header history link, and the status side panel)
        h = us_html(get(c, us_url("wagtailusers_groups:edit"; pk = test_group.id)))
        @test occursin(Regex("<div class=\"w-slim-header\"><a href=\"" * us_url("wagtailusers_groups:history"; pk = test_group.id) * "\""), h)
        @test occursin("Last updated Just now by test@email.com", h)
        @test get(c, us_url("wagtailusers_groups:usage"; pk = test_group.id)).status == 200
    end
end

@testset "TestGroupViewSet" begin
    us_block() do
        c = Client(); cms_login(c)
        # test_get_viewset_cls_with_custom_form (a custom group form: WAGTAIL_GROUP_FORM, a name with a prefix it adds)
        function al_group_form(; data = nothing, instance = nothing)
            f = cms_group_form(; data, instance)
            f.name = "CustomGroupForm"
            f
        end
        override_settings(; WAGTAIL_GROUP_FORM = al_group_form) do
            r = get(c, us_url("wagtailusers_groups:add"))
            @test r.status == 200 && r.context["form"].name == "CustomGroupForm"
            r = us_group_post(c, us_url("wagtailusers_groups:add"), Dict("name" => "cmstest custom"))
            @test us_redirects(r, us_url("wagtailusers_groups:index"))
            g = get(objects(Juango.Group); name = "cmstest custom")
            @test get(c, us_url("wagtailusers_groups:edit"; pk = g.id)).context["form"].name == "CustomGroupForm"
        end
    end
end
# (TestUserViewSet: get_viewset_cls and the custom user model's forms, left out, see the header; its
# test_registered_permissions is TestAdminPermissions below)

# --- TestAuthorisation*View: the views for users with only some of the permissions --------------------------------------

@testset "TestAuthorisationViews" begin
    us_block() do
        test_user = us_user("us-testuser")
        "A user with access to the editor and `codes` on users."
        function limited(name, codes)
            u = us_user(name)
            Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
            for code in codes
                Juango.add!(u.user_permissions, us_perm(Juango.User, code * "_user"))
            end
            c = Client(); force_login!(c, u)
            c
        end
        # TestAuthorisationIndexView: test_simple (without the permissions: denied), test_authorised
        c0 = limited("us-nobody", String[])
        @test us_redirects(get(c0, us_url("wagtailusers_users:index")), us_home())
        @test get(limited("us-viewer", ["view"]), us_url("wagtailusers_users:index")).status == 200
        # TestAuthorisationCreateView
        @test us_redirects(get(c0, us_url("wagtailusers_users:add")), us_home())
        ca = limited("us-adder", ["add"])
        @test get(ca, us_url("wagtailusers_users:add")).status == 200
        d = Dict("username" => "us-new", "email" => "us-new@example.com", "first_name" => "N", "last_name" => "U", "password1" => "password", "password2" => "password")
        @test us_redirects(post(c0, us_url("wagtailusers_users:add"), d), us_home())
        @test !exists(filter(objects(Juango.User); username = "us-new"))
        @test us_redirects(post(ca, us_url("wagtailusers_users:add"), d), us_url("wagtailusers_users:index"))
        @test exists(filter(objects(Juango.User); username = "us-new"))
        # TestAuthorisationEditView
        edit = us_url("wagtailusers_users:edit"; pk = test_user.id)
        @test us_redirects(get(c0, edit), us_home())
        cc = limited("us-changer", ["change"])
        @test get(cc, edit).status == 200
        d = Dict("username" => "us-testuser", "email" => "us-testuser@email.com", "first_name" => "Edited", "last_name" => "User",
                 "password1" => "", "password2" => "", "is_active" => "on")
        @test us_redirects(post(c0, edit, d), us_home())
        @test us_reload(test_user).first_name == ""
        @test us_redirects(post(cc, edit, d), us_url("wagtailusers_users:index"))
        @test us_reload(test_user).first_name == "Edited"
        # TestAuthorisationDeleteView
        del = us_url("wagtailusers_users:delete"; pk = test_user.id)
        @test us_redirects(get(c0, del), us_home())
        cd = limited("us-deleter", ["delete"])
        @test get(cd, del).status == 200
        @test us_redirects(post(c0, del), us_home()) && exists(filter(objects(Juango.User); id = test_user.id))
        @test us_redirects(post(cd, del), us_url("wagtailusers_users:index")) && !exists(filter(objects(Juango.User); id = test_user.id))
    end
end

@testset "TestAdminPermissions" begin
    us_block() do
        # test_registered_user_permissions
        ct = get_for_model(Juango.get_user_model())
        codes = Set(p.codename for p in JuangoCMS.registered_permissions() if p.content_type_id == ct.id)
        @test codes == Set(["add_user", "change_user", "delete_user"])
    end
end

@testset "Users and Groups menu items" begin
    us_block() do
        c = Client(); cms_login(c)
        html = us_html(get(c, us_home()))
        @test occursin("href=\"/admin/users/\"", html) && occursin("href=\"/admin/groups/\"", html)
        # (a user with access to the editor but no permission on users or groups: neither item)
        u = us_user("us-plain")
        Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = "access_admin"))
        c2 = Client(); force_login!(c2, u)
        html = us_html(get(c2, us_home()))
        @test !occursin("href=\"/admin/users/\"", html) && !occursin("href=\"/admin/groups/\"", html)
    end
end
