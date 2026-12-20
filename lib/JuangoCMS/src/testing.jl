# --- test helpers for a project's page types (Wagtail's wagtail.test.utils: WagtailPageTestCase and form_data) ----------
#
#     @testset "blog pages" begin
#         @test assert_can_create_at(BlogIndex, BlogPost)
#         @test assert_can_create(home, BlogPost, nested_form_data(Dict("title" => "Hello", "body" => rich_text("<p>Hi</p>")));
#                                 client = logged_in_client)
#         @test assert_page_is_renderable(post)
#         @test assert_page_is_editable(post)
#     end
#
# Wagtail's assertion methods are functions here, as Juango's `assert_contains`: each returns `true` or throws an
# `AssertionError` that says what was wrong (with `msg` instead, when given). Those that make requests take the test
# `client` (by default a new one that raises a view's exceptions, as Django's: a 500 fails the assertion too); those that
# need a user log one in and out again.

"A test client that raises the views' exceptions (Django's default `raise_request_exception=True`)."
page_test_client() = Juango.Client(; raise_request_exception = true)

"The test failure of a page assertion: `msg` when given (Wagtail's `_formatMessage` with longMessage off), else `default`."
page_assert_fail(msg, default) = throw(AssertionError(msg === nothing ? default : string(msg)))

page_label(@nospecialize(T)) = (m = Juango.modelmeta(T); string(m.app, ".", lowercase(string(nameof(T)))))

"""
    assert_can_create_at(parent_model, child_model; msg = nothing) -> true

A `child_model` page can be created under a `parent_model` page (Wagtail's `assertCanCreateAt`): it's one of the
parent type's `allowed_subpage_models`.
"""
function assert_can_create_at(@nospecialize(parent_model), @nospecialize(child_model); msg = nothing)
    any(M -> M === child_model, allowed_subpage_models(parent_model)) ||
        page_assert_fail(msg, "Can not create a $(page_label(child_model)) under a $(page_label(parent_model))")
    true
end

"""
    assert_can_not_create_at(parent_model, child_model; msg = nothing) -> true

A `child_model` page can't be created under a `parent_model` page (Wagtail's `assertCanNotCreateAt`).
"""
function assert_can_not_create_at(@nospecialize(parent_model), @nospecialize(child_model); msg = nothing)
    any(M -> M === child_model, allowed_subpage_models(parent_model)) &&
        page_assert_fail(msg, "Can create a $(page_label(child_model)) under a $(page_label(parent_model))")
    true
end

"""
    assert_allowed_subpage_types(parent_model, child_models; msg = nothing) -> true

The page types that can be created under `parent_model` are exactly `child_models` (Wagtail's
`assertAllowedSubpageTypes`), which may differ from its `subpage_types` when the children have `parent_page_types`.
"""
function assert_allowed_subpage_types(@nospecialize(parent_model), child_models; msg = nothing)
    got, want = Set{Any}(allowed_subpage_models(parent_model)), Set{Any}(child_models)
    got == want || page_assert_fail(msg, "The page types allowed under $(page_label(parent_model)) are $(sort!([page_label(T) for T in got])), " *
                                         "not $(sort!([page_label(T) for T in want]))")
    true
end

"""
    assert_allowed_parent_page_types(child_model, parent_models; msg = nothing) -> true

The page types `child_model` can be created under are exactly `parent_models` (Wagtail's `assertAllowedParentPageTypes`).
"""
function assert_allowed_parent_page_types(@nospecialize(child_model), parent_models; msg = nothing)
    got, want = Set{Any}(allowed_parent_page_models(child_model)), Set{Any}(parent_models)
    got == want || page_assert_fail(msg, "The page types $(page_label(child_model)) is allowed under are $(sort!([page_label(T) for T in got])), " *
                                         "not $(sort!([page_label(T) for T in want]))")
    true
end

"""
    assert_can_create(parent, child_model, data; client = Client(), publish = true, msg = nothing) -> true

A `child_model` page can be created under the page `parent` by posting `data` to the editor's create view (Wagtail's
`assertCanCreate`): the type is allowed there, the form is valid (else the failure lists its errors), and the editor
redirects to the parent's listing (with `publish`, the default: "action-publish" is added) or to the new page's edit
view. `client` must be logged in as a user who may add the page. A `slug` is made from the `title` when there's none.
"""
function assert_can_create(@nospecialize(parent), @nospecialize(child_model), data; client = page_test_client(), publish::Bool = true, msg = nothing)
    assert_can_create_at(specific_class(parent), child_model; msg)
    d = Dict{String,Any}(string(k) => v for (k, v) in data)
    !haskey(d, "slug") && haskey(d, "title") && (d["slug"] = Juango.slugify(string(d["title"])))
    publish && (d["action-publish"] = "action-publish")
    m = Juango.modelmeta(child_model)
    add_url = admin_url("add"; app = m.app, model = lowercase(string(nameof(child_model))), parent_page_id = parent.id)
    r = Juango.post(client, add_url, d; follow = true)
    label = page_label(child_model)
    r.status == 200 || page_assert_fail(msg, "Creating a $label returned a $(r.status)")
    chain = Juango.redirect_chain(r)
    if isempty(chain)
        # (the editor's form: the page form among the contexts of the templates rendered, Form or ClusterForm)
        ctxs = r.context isa Juango.ContextList ? r.context.contexts : r.context isa AbstractDict ? [r.context] : Any[]
        forms = Any[d["form"] for d in ctxs if haskey(d, "form") && (d["form"] isa Juango.Form || d["form"] isa ClusterForm)]
        isempty(forms) && page_assert_fail(msg, "Creating a page failed unusually")
        i = findfirst(f -> !isempty(plain_form(f).errors), forms)
        errs = plain_form(forms[something(i, 1)]).errors
        isempty(errs) && page_assert_fail(msg, "Creating a page failed for an unknown reason")
        lines = join(["  $f:\n    " * join(string.(es), "\n    ") for (f, es) in sort!(collect(pairs(errs)); by = p -> string(first(p)))], "\n")
        page_assert_fail(msg, "Validation errors found when creating a $label:\n$lines")
    end
    expected = publish ? admin_url("explore"; parent_page_id = parent.id) :
                         admin_url("edit"; page_id = last(collect(order_by(objects(Page), :id))).id)
    [(Juango.local_url(u), s) for (u, s) in chain] == [(expected, 302)] ||
        page_assert_fail(msg, "Creating a page $label didn't redirect the user to the expected page $expected, but to $chain")
    true
end

"The path of `page` (on `route_path`, for a page with several routes), as Wagtail's assertions build it."
function page_test_path(@nospecialize(page), route_path, req)
    path = something(page_url(page, req), "")
    route_path == "/" ? path : rstrip(path, '/') * "/" * lstrip(route_path, '/')
end

"Wagtail's `get_dummy_request()`: a GET of / on the default site's host."
function page_test_request()
    site = first(filter(objects(Site); is_default_site = true))
    host = site === nothing ? "localhost" : site.port == 80 ? site.hostname : "$(site.hostname):$(site.port)"
    get(Juango.RequestFactory(; host), "/")
end

"""
    assert_page_is_routable(page, route_path = "/"; msg = nothing) -> true

`page` can be routed to without an `Http404` (Wagtail's `assertPageIsRoutable`): its site's root page routes the
page's path (with `route_path` added, for a page type with several routes). A page that isn't live, or isn't on a
site, fails.
"""
function assert_page_is_routable(@nospecialize(page), route_path = "/"; msg = nothing)
    req = page_test_request()
    path = page_test_path(page, route_path, req)
    site = page_site(page)
    site === nothing && page_assert_fail(msg, "Failed to route to \"$(nameof(typeof(page)))\" for $route_path \"$(page.title)\". The page does not belong to any sites.")
    parts = String[c for c in split(path, '/') if !isempty(c)]
    try
        route(specific(localized(site.root_page)), req, parts)
    catch e
        e isa Http404 || rethrow()
        page_assert_fail(msg, "Failed to route to \"$route_path\" for $(nameof(typeof(page))) \"$(page.title)\". A Http404 was raised for path: \"$path\".")
    end
    true
end

"""
    assert_page_is_renderable(page, route_path = "/"; client = Client(), query_data = nothing, post_data = nothing,
                              user = nothing, accept_404 = false, accept_redirect = false, msg = nothing) -> true

`page` renders without an error (Wagtail's `assertPageIsRenderable`): a GET of its URL (a POST of `post_data`, when
given), with `query_data` as the query string, by `user` when given, answers 200, or 404 with `accept_404`, or a
301/302 with `accept_redirect`.
"""
function assert_page_is_renderable(@nospecialize(page), route_path = "/"; client = page_test_client(), query_data = nothing, post_data = nothing,
                                   user = nothing, accept_404::Bool = false, accept_redirect::Bool = false, msg = nothing)
    user === nothing || Juango.force_login!(client, user)
    path = page_test_path(page, route_path, page_test_request())
    resp = try
        post_data === nothing ? Juango.get(client, path; query_params = query_data) :
                                Juango.post(client, path, Dict{String,Any}(string(k) => v for (k, v) in post_data); query_params = query_data)
    catch e
        page_assert_fail(msg, "Failed to render route \"$route_path\" for $(nameof(typeof(page))) \"$(page.title)\":\n$(sprint(showerror, e))")
    finally
        user === nothing || Juango.logout!(client)
    end
    (resp.status == 200 || (accept_404 && resp.status == 404) || (accept_redirect && resp.status in (301, 302))) && return true
    page_assert_fail(msg, "Failed to render route \"$route_path\" for $(nameof(typeof(page))) \"$(page.title)\":\nA HTTP $(resp.status) response was received for path: \"$path\".")
end

"The superuser a page assertion logs in when it's given no user (Wagtail's `create_superuser(name)`), made once."
function page_test_superuser(name)
    u = first(filter(objects(Juango.User); username = name))
    u === nothing || return u
    create(Juango.User; username = name, email = name * "@example.com", password = "!", is_superuser = true, is_staff = true, is_active = true)
end

"""
    assert_page_is_editable(page; client = Client(), post_data = nothing, user = nothing, msg = nothing) -> true

The editor's edit view works for `page` (Wagtail's `assertPageIsEditable`): a GET answers 200, and a POST of
`post_data` (else the edit form's own data, read from the GET's HTML, with "action-publish") doesn't raise. It's done
by `user` (who must be able to edit the page), else by a superuser ("assertpageiseditable"). The page is saved again
afterwards, to undo the POST's changes on the object.
"""
function assert_page_is_editable(@nospecialize(page); client = page_test_client(), post_data = nothing, user = nothing, msg = nothing)
    if user !== nothing
        can_edit(page_permissions(page, user)) ||
            page_assert_fail(msg, "Failed to load edit view for $(nameof(typeof(page))) \"$(page.title)\":\nUser \"$(user.username)\" have insufficient permissions.")
    else
        user = page_test_superuser("assertpageiseditable")
    end
    Juango.force_login!(client, user)
    path = admin_url("edit"; page_id = page.id)
    resp = try
        Juango.get(client, path)
    catch e
        Juango.logout!(client)
        page_assert_fail(msg, "Failed to load edit view via GET for $(nameof(typeof(page))) \"$(page.title)\":\n$(sprint(showerror, e))")
    end
    if resp.status != 200
        Juango.logout!(client)
        page_assert_fail(msg, "Failed to load edit view via GET for $(nameof(typeof(page))) \"$(page.title)\":\nReceived response with HTTP status code: $(resp.status).")
    end
    data = if post_data !== nothing
        Dict{String,Any}(string(k) => v for (k, v) in post_data)
    else
        d = querydict_from_html(String(resp.body); form_id = "page-edit-form")
        d["action-publish"] = ""
        d
    end
    try
        r = Juango.post(client, path, data)
        r.status >= 500 && error("Received response with HTTP status code: $(r.status).")
    catch e
        page_assert_fail(msg, "Failed to load edit view via POST for $(nameof(typeof(page))) \"$(page.title)\":\n$(sprint(showerror, e))")
    finally
        save!(page)                # (undo any changes to page)
        Juango.logout!(client)
    end
    true
end

"""
    assert_page_is_previewable(page; mode = "", client = Client(), post_data = nothing, user = nothing, msg = nothing) -> true

The editor's preview of `page` loads in `mode` (Wagtail's `assertPageIsPreviewable`): a POST of `post_data` (else the
edit form's data, read from the edit view) to the preview answers `{"is_valid": true, "is_available": true}`, and the
GET of the preview doesn't raise. It's done by `user`, else by a superuser ("assertpageispreviewable").
"""
function assert_page_is_previewable(@nospecialize(page); mode = "", client = page_test_client(), post_data = nothing, user = nothing, msg = nothing)
    user === nothing && (user = page_test_superuser("assertpageispreviewable"))
    Juango.force_login!(client, user)
    fail_preview(e) = page_assert_fail(msg, "Failed to load preview for $(nameof(typeof(page))) \"$(page.title)\" with mode=\"$mode\":\n" *
                                            (e isa Exception ? sprint(showerror, e) : string(e)))
    data = if post_data === nothing
        querydict_from_html(String(Juango.get(client, admin_url("edit"; page_id = page.id)).body); form_id = "page-edit-form")
    else
        Dict{String,Any}(string(k) => v for (k, v) in post_data)
    end
    preview_path = admin_url("preview_on_edit"; page_id = page.id)
    try
        r = Juango.post(client, preview_path, data; query_params = Dict("mode" => mode))
        r.status == 200 || fail_preview("Received response with HTTP status code: $(r.status).")
        Juango.json_value(r) == Dict("is_valid" => true, "is_available" => true) || fail_preview("The preview's answer was $(String(r.body))")
    catch e
        Juango.logout!(client)
        e isa AssertionError && rethrow()
        fail_preview(e)
    end
    try
        r = Juango.get(client, preview_path; query_params = Dict("mode" => mode))
        r.status >= 500 && error("Received response with HTTP status code: $(r.status).")
    catch e
        fail_preview(e)
    finally
        Juango.logout!(client)
    end
    true
end

# --- form data (Wagtail's wagtail.test.utils.form_data) ---------------------------------------------------------------

"""
    nested_form_data(data) -> Dict{String,Any}

Nested dicts and vectors flattened into form data, the keys joined with hyphens (Wagtail's `nested_form_data`):
`nested_form_data(Dict("foo" => "bar", "parent" => Dict("child" => "field")))` is
`Dict("foo" => "bar", "parent-child" => "field")`. A vector's items are numbered from 0.
"""
function nested_form_data(data)
    out = Dict{String,Any}()
    nested_form_data_into!(out, "", data)
    out
end
function nested_form_data_into!(out, prefix, data)
    items = data isa AbstractDict ? pairs(data) : (string(i - 1) => v for (i, v) in enumerate(data))
    for (k, v) in items
        key = isempty(prefix) ? string(k) : prefix * "-" * string(k)
        if v isa AbstractDict || (v isa AbstractVector && !(v isa AbstractString))
            nested_form_data_into!(out, key, v)
        else
            out[key] = v
        end
    end
    out
end

"""
    streamfield(items) -> Dict{String,Any}

A StreamField's form data from `(block_type, value)` pairs (Wagtail's `streamfield`), for `nested_form_data` under the
field's name: `nested_form_data(Dict("content" => streamfield([("text", "Hello, world")])))` gives `content-count`,
`content-0-type`, `content-0-value`, `content-0-order` and `content-0-deleted`. A StructBlock's value is a Dict.
"""
function streamfield(items)
    d = Dict{String,Any}(string(i - 1) => Dict{String,Any}("type" => string(t), "value" => v, "deleted" => "", "order" => string(i - 1))
                         for (i, (t, v)) in enumerate(items))
    d["count"] = string(length(items))
    d
end

"""
    inline_formset(items; initial = 0, min = 0, max = 1000) -> Dict{String,Any}

An InlinePanel's formset form data from each child's field values (Wagtail's `inline_formset`), for `nested_form_data`
under the relation's name: each child gets `ORDER` and `DELETE`, and the management form `TOTAL_FORMS`,
`INITIAL_FORMS`, `MIN_NUM_FORMS` and `MAX_NUM_FORMS`.
"""
function inline_formset(items; initial = 0, min = 0, max = 1000)
    d = Dict{String,Any}(string(i - 1) => merge(Dict{String,Any}("ORDER" => string(i - 1), "DELETE" => ""),
                                                 Dict{String,Any}(string(k) => v for (k, v) in item))
                         for (i, item) in enumerate(items))
    merge!(d, Dict{String,Any}("TOTAL_FORMS" => string(length(items)), "INITIAL_FORMS" => string(initial),
                               "MIN_NUM_FORMS" => string(min), "MAX_NUM_FORMS" => string(max)))
end

"""
    rich_text(value; editor = "default", features = nothing) -> String

HTML-like rich text in the form the rich text editor posts it (Wagtail's `rich_text`): JuangoCMS's editor posts HTML,
so this is `value` with what `features` (the default features when `nothing`) don't allow taken out. JuangoCMS has one
editor, "default".
"""
function rich_text(value; editor = "default", features = nothing)
    editor == "default" || throw(ArgumentError("JuangoCMS has one rich text editor, \"default\": not $(repr(editor))"))
    c = EditorHTMLConverter(features === nothing ? DEFAULT_RICHTEXT_FEATURES : String[string(f) for f in features])
    from_database_format(c, to_database_format(c, string(value)))
end

"""
    querydict_from_html(html; form_id = nothing, form_index = 0, exclude_csrf = true) -> Dict{String,Any}

The data a form in `html` would post as it stands (Wagtail's `querydict_from_html`): the form with id `form_id`, else
the `form_index`th (from 0). Inputs give their values (checked checkboxes and radio buttons only), textareas their
text, selects their selected options (else the first); several values of one name are a vector. The CSRF token is
left out unless `exclude_csrf = false`. An `ArgumentError` when there's no such form.
"""
function querydict_from_html(html::AbstractString; form_id = nothing, form_index::Integer = 0, exclude_csrf::Bool = true)
    forms = Any[]
    collect_forms!(forms, Juango.parse_html(html))
    if form_id !== nothing
        i = findfirst(f -> html_attr(f, "id") == form_id, forms)
        i === nothing && throw(ArgumentError("No form was found with id \"$form_id\"."))
        return querydict_from_form(forms[i], exclude_csrf)
    end
    form_index + 1 <= length(forms) || throw(ArgumentError("No form was found with index: $form_index."))
    querydict_from_form(forms[form_index + 1], exclude_csrf)
end
html_attr(el, name) = (i = findfirst(p -> first(p) == name, el.attrs); i === nothing ? nothing : last(el.attrs[i]))
html_elements(el, tag) = (out = Any[]; walk_html(c -> c.tag == tag && push!(out, c), el); out)
function walk_html(f, el)
    for c in el.children
        c isa Juango.HtmlElement || continue
        f(c)
        walk_html(f, c)
    end
end
function collect_forms!(forms, nodes)
    for n in nodes
        n isa Juango.HtmlElement || continue
        n.tag == "form" ? push!(forms, n) : collect_forms!(forms, n.children)
    end
end
html_text(el) = join((c isa Juango.HtmlElement ? html_text(c) : string(c) for c in el.children), "")
function querydict_from_form(form, exclude_csrf::Bool)
    data = Dict{String,Any}()
    append_value!(name, v) = (old = get(data, name, nothing); data[name] = old === nothing ? v : old isa Vector ? push!(old, v) : String[old, v])
    for el in html_elements(form, "input")
        name = html_attr(el, "name")
        (name === nothing || isempty(name)) && continue
        type = something(html_attr(el, "type"), "")
        if type in ("checkbox", "radio")
            html_attr(el, "checked") === nothing && continue
            type == "radio" ? (data[name] = something(html_attr(el, "value"), "")) : append_value!(name, something(html_attr(el, "value"), ""))
        elseif !(exclude_csrf && name == "csrfmiddlewaretoken")
            data[name] = something(html_attr(el, "value"), "")
        end
    end
    for el in html_elements(form, "textarea")
        name = html_attr(el, "name")
        name === nothing || (data[name] = html_text(el))
    end
    for el in html_elements(form, "select")
        name = html_attr(el, "name")
        name === nothing && continue
        options = html_elements(el, "option")
        selected = filter(o -> html_attr(o, "selected") !== nothing, options)
        if !isempty(selected)
            for o in selected
                append_value!(name, something(html_attr(o, "value"), html_text(o)))
            end
        elseif !isempty(options)
            data[name] = something(html_attr(options[1], "value"), html_text(options[1]))
        end
    end
    data
end
