# The image library's admin (src/admin/images.jl), with Wagtail's own tests ported: wagtail/images/tests/
# test_admin_views.py (the listing, adding, editing and deleting images, the chooser and its upload, the multiple
# uploader, the URL generator and its preview, and what limited permissions allow). Wagtail's test classes are the
# testsets, their test methods comments. Left out, each noted where it would be: bulk actions (in cms_bulk_actions.jl), external storages, AVIF/HEIC/WebP uploads (Juango's default formats are GIF, JPG, JPEG
# and PNG: the expected "Supported formats" and `accept` values are Juango's), custom image models, the UploadedFile
# flow of the multiple uploader, exact query counts, breadcrumbs, draftail.js and the escapejs render_to_string tests.
# julia --project=test lib/JuangoCMS/test/cms_images_admin.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- helpers (all named ia_: test files share one process) -----------------------------------------------------------

const IA_COLOURS = Dict("white" => (255, 255, 255, 255), "red" => (255, 0, 0, 255))
"The bytes of Wagtail's get_test_image_file: a PNG of one colour (640×480 white by default)."
ia_png_bytes(; colour = "white", size = (640, 480)) =
    JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(size[1], size[2], IA_COLOURS[colour]))
"Wagtail's get_test_image_file, as an upload."
ia_png(name = "test.png"; colour = "white", size = (640, 480)) = UploadedFile(name, ia_png_bytes(; colour, size); content_type = "image/png")
"Django's SimpleUploadedFile(name, content) (its content type is text/plain unless given)."
ia_upload(name, bytes; content_type = "text/plain") = UploadedFile(name, Vector{UInt8}(bytes); content_type = content_type)
"Wagtail's get_test_image_file_svg."
ia_svg_bytes() = Vector{UInt8}("""<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd">
<svg version="1.1" id="Layer_1" xmlns="http://www.w3.org/2000/svg" width="100" height="100" viewBox="0 0 100 100">
</svg>""")
"Wagtail's `Image.objects.create(title=..., file=get_test_image_file(size=...), ...)`."
ia_image(; title = "Test image", size = (640, 480), kw...) = create(Image; title = title, file = ia_png(; size = size), kw...)
ia_reload(img) = get(objects(Image); id = img.id)
ia_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
ia_json(r) = Juango.JSON.parse(text(r))
ia_errors(form, field) = String[string(e) for e in get(form.errors, Symbol(field), String[])]
"Django's assertRedirects (without fetching the target)."
ia_redirects(r, url) = r.status == 302 && Juango.getheader(r, "Location") == url
const IA_DENIED = "Sorry, you do not have permission to access this area."
"Wagtail's permission_denied: a redirect to the dashboard, with a message."
ia_denied(c, r) = ia_redirects(r, ia_url("home")) && IA_DENIED in cms_messages(c, r)
ia_root_collection() = get(objects(Collection); depth = 1)
ia_collection(name; parent = ia_root_collection()) = add_child!(parent; name = name)
"A model permission: `access_admin`, or one of the image's (`add_image`, `change_image`, `choose_image`, ...)."
ia_perm(code) = code == "access_admin" ? get(objects(Juango.Permission); codename = "access_admin") :
                get(objects(Juango.Permission); content_type = get_for_model(Image), codename = code)
"A group (named \"cmstest ...\": cms_block deletes those) with these model permissions."
function ia_group(name; perms = ())
    g = create(Juango.Group; name = "cmstest " * name)
    foreach(p -> Juango.add!(g.permissions, ia_perm(p)), perms)
    g
end
"Wagtail's create_user (\"ia-<name>\"), in these groups, with these model permissions."
function ia_user(name; superuser::Bool = false, groups = (), perms = ())
    u = superuser ? Juango.create_superuser("ia-" * name, name * "@example.com") : Juango.create_user("ia-" * name, name * "@example.com")
    foreach(g -> Juango.add!(u.groups, g), groups)
    foreach(p -> Juango.add!(u.user_permissions, ia_perm(p)), perms)
    u
end
"A client logged in as `u`."
ia_client(u) = (c = Client(); force_login!(c, u); c)
"Wagtail's `self.login()`: a client and its superuser."
ia_login() = (c = Client(); u = cms_login(c); (c, u))
"Wagtail's `self.user.is_superuser = False; self.user.user_permissions.add(access_admin)`."
function ia_demote!(u, perms = ("access_admin",))
    u.is_superuser = false
    save!(u)
    foreach(p -> Juango.add!(u.user_permissions, ia_perm(p)), perms)
    u
end
"Wagtail's TestCase without a fixture: the cms app, its root collection, the root and home pages and the default site (as its migrations make them)."
function ia_block(f; kw...)
    cms_block(; fixture = false, kw...) do
        try
            Juango.add_root!(Collection; name = "Root")
            ct = get_for_model(Page)
            create(Page; title = "Root", draft_title = "Root", slug = "root", content_type_id = ct.id, path = "0001", depth = 1,
                   numchild = 1, url_path = "/")
            home = create(Page; title = "Welcome to your new JuangoCMS site!", draft_title = "Welcome to your new JuangoCMS site!",
                          slug = "home", content_type_id = ct.id, path = "00010001", depth = 2, numchild = 0, url_path = "/home/")
            create(JuangoCMS.Site; hostname = "localhost", root_page_id = home.id, is_default_site = true)
            JuangoCMS.clear_site_root_paths_cache!()
            f()
        finally
            delete!(filter(objects(Juango.User); username__startswith = "ia-"))
        end
    end
end

# (BeautifulSoup's select, on JuangoCMS's HTML tree: tags, .classes, #ids, [attr] and [attr=value], and descendants)
ia_soup(html) = JuangoCMS.parse_html_tree(String(html))
ia_soup(r::Juango.HttpResponse) = ia_soup(text(r))
function ia_tags(n, out = Any[])
    for c in n.children
        c isa JuangoCMS.HTag || continue
        push!(out, c)
        ia_tags(c, out)
    end
    out
end
function ia_compound(s)
    m = match(r"^[A-Za-z][A-Za-z0-9-]*", s)
    tag = m === nothing ? nothing : lowercase(m.match)
    rest = m === nothing ? s : s[length(m.match)+1:end]
    classes, attrs = String[], Tuple{String,Union{Nothing,String}}[]
    for a in eachmatch(r"\.([\w-]+)|#([\w-]+)|\[([\w-]+)(?:=(?:\"([^\"]*)\"|'([^']*)'|([^\]]*)))?\]", rest)
        if a[1] !== nothing
            push!(classes, a[1])
        elseif a[2] !== nothing
            push!(attrs, ("id", a[2]))
        else
            v = a[4] !== nothing ? a[4] : a[5] !== nothing ? a[5] : a[6]
            push!(attrs, (a[3], v === nothing ? nothing : String(v)))
        end
    end
    (tag, classes, attrs)
end
function ia_matches(t, (tag, classes, attrs))
    tag === nothing || t.name == tag || return false
    cls = split(something(JuangoCMS.attr(t, "class"), ""))
    all(c -> c in cls, classes) || return false
    all(((k, v),) -> JuangoCMS.has_attr(t, k) && (v === nothing || JuangoCMS.attr(t, k) == v), attrs)
end
function ia_split_selector(sel)
    parts, buf, depth, quote_ = String[], IOBuffer(), 0, nothing
    for ch in sel
        if quote_ !== nothing
            ch == quote_ && (quote_ = nothing)
        elseif ch in ('"', '\'')
            quote_ = ch
        elseif ch == '['
            depth += 1
        elseif ch == ']'
            depth -= 1
        elseif isspace(ch) && depth == 0
            s = String(take!(buf))
            isempty(s) || push!(parts, s)
            continue
        end
        print(buf, ch)
    end
    s = String(take!(buf))
    isempty(s) || push!(parts, s)
    parts
end
"The tags under `n` that `sel` selects (in document order)."
function ia_select(n, sel)
    n isa AbstractString && (n = ia_soup(n))
    cs = map(ia_compound, ia_split_selector(sel))
    filter(ia_tags(n)) do t
        ia_matches(t, cs[end]) || return false
        i, p = length(cs) - 1, t.parent
        while i >= 1 && p !== nothing && p !== n
            ia_matches(p, cs[i]) && (i -= 1)
            p = p.parent
        end
        i == 0
    end
end
ia_select_one(n, sel) = (ts = ia_select(n, sel); isempty(ts) ? nothing : ts[1])
ia_attr(t, k) = t === nothing ? nothing : JuangoCMS.attr(t, k)
ia_strings(n) = n isa JuangoCMS.HText ? String[n.text] : reduce(vcat, (ia_strings(c) for c in n.children); init = String[])
"BeautifulSoup's get_text(separator, strip=True)."
ia_text(n; sep = "") = join(filter(!isempty, map(strip, ia_strings(n))), sep)

"Django's filesizeformat, with its non-breaking space."
function ia_filesizeformat(n)
    n < 1024 && return n == 1 ? "1 byte" : "$n bytes"
    n < 1024^2 && return string(round(n / 1024; digits = 1)) * " KB"
    string(round(n / 1024^2; digits = 1)) * " MB"
end
"urllib.parse.quote(s, safe=RFC3986_SUBDELIMS + \"/~:@\")."
ia_quote(s) = join(c in "!\$&'()*+,;=/~:@-._" || ('a' <= c <= 'z') || ('A' <= c <= 'Z') || ('0' <= c <= '9') ? string(c) :
                   join("%" * uppercase(string(b; base = 16, pad = 2)) for b in codeunits(string(c))) for c in s)
"Django's urlencode({k: v}) of one value (everything but unreserved characters escaped)."
ia_urlencode(k, v) = k * "=" * join(c in "-._~" || ('a' <= c <= 'z') || ('A' <= c <= 'Z') || ('0' <= c <= '9') ? string(c) :
                                    join("%" * uppercase(string(b; base = 16, pad = 2)) for b in codeunits(string(c))) for c in v)
"The result URL the URL generator shows for `spec`."
ia_serve_url(img, spec) = "http://localhost/images/$(ia_quote(JuangoCMS.generate_signature(img.id, spec)))/$(img.id)/$spec/"

# --- TestImageIndexView ----------------------------------------------------------------------------------------------

"Wagtail's TestImageIndexView.setUp: a logged-in superuser and two 1×1 images."
function ia_index_setup()
    c, user = ia_login()
    kitten = ia_image(; title = "a cute kitten", size = (1, 1))
    puppy = ia_image(; title = "a cute puppy", size = (1, 1))
    (; c, user, kitten, puppy)
end
ia_index(c, params = Dict{String,Any}()) = get(c, ia_url("images_index"); data = params)

@testset "wagtail test_admin_views: TestImageIndexView" begin
    ia_block() do
        # test_simple
        s = ia_index_setup()
        r = ia_index(s.c)
        @test r.status == 200 && "cms/admin/images/index.html" in r.templates
        @test occursin("Add an image", text(r)) && !occursin("This field is required.", text(r))
        @test occursin("a cute kitten", text(r)) && occursin("a cute puppy", text(r))
        # test_empty_q
        r = ia_index(s.c, Dict("q" => ""))
        @test r.status == 200 && r.context["query_string"] == ""
        @test occursin("Add an image", text(r)) && !occursin("This field is required.", text(r))
        @test occursin("a cute kitten", text(r)) && occursin("a cute puppy", text(r))
        # test_pagination
        for p in ["0", "1", "-1", "9999", "Not a page"]
            @test (p, ia_index(s.c, Dict("p" => p)).status) == (p, 200)
        end
        # test_order_by_title
        r = ia_index(s.c, Dict("ordering" => "title"))
        @test r.status == 200 && r.context["page_obj"].object_list[1] == s.kitten && r.context["page_obj"].object_list[2] == s.puppy
        # test_valid_orderings
        for o in ["title", "-title", "created_at", "-created_at", "file_size", "-file_size", "usage_count", "-usage_count"]
            r = ia_index(s.c, Dict("ordering" => o))
            @test r.status == 200 && r.context["current_ordering"] == o
        end
        # test_default_ordering_used_if_invalid_ordering_provided
        r = ia_index(s.c, Dict("ordering" => "bogus"))
        @test r.status == 200 && r.context["current_ordering"] == "-created_at"
        @test r.context["page_obj"].object_list[1] == s.puppy && r.context["page_obj"].object_list[2] == s.kitten
        # test_search_form_rendered
        r = ia_index(s.c)
        @test length(ia_select(text(r), "form[action=\"$(ia_url("images_index_results"))\"][method=get][role=search]")) == 1
        # test_correct_layout_is_passed_to_context
        @test ia_index(s.c).context["layout"] == "grid"
        @test ia_index(s.c, Dict("layout" => "list")).context["layout"] == "list"
        @test ia_index(s.c, Dict("layout" => "grid")).context["layout"] == "grid"
        # test_layout_when_layout_is_list
        soup = ia_soup(ia_index(s.c, Dict("layout" => "list")))
        @test ia_select_one(soup, "table.listing") !== nothing && ia_select_one(soup, "ul.listing.horiz.images") === nothing
        # test_layout_when_layout_is_grid, test_layout_when_no_layout_is_passed, test_layout_when_layout_is_invalid
        for params in [Dict("layout" => "grid"), Dict{String,Any}(), Dict("layout" => "invalid")]
            soup = ia_soup(ia_index(s.c, params))
            @test ia_select_one(soup, "table.listing") === nothing && ia_select_one(soup, "ul.listing.horiz.images") !== nothing
        end
        # test_image_is_present_in_image_preview_column
        soup = ia_soup(ia_index(s.c, Dict("layout" => "list")))
        td = ia_select_one(soup, "td.image-preview")
        @test td !== nothing && ia_select_one(td, "img") !== nothing
        # test_title_and_filename_are_present_in_title_column
        td = ia_select_one(soup, "td.title.title-with-filename")
        @test td !== nothing && ia_select_one(td, "div.title-wrapper") !== nothing && ia_select_one(td, "div.filename-wrapper") !== nothing
        # test_list_layout_contains_required_table_headers
        headers = [ia_text(th) for th in ia_select(soup, "th")]
        @test all(h -> h in headers, ["Preview", "Title", "Collection", "Created"])
        # test_layout_toggle_button_in_list_layout, test_layout_toggle_button_in_grid_layout
        @test ia_select_one(soup, "label.w-layout-toggle-button") !== nothing
        @test ia_select_one(ia_soup(ia_index(s.c, Dict("layout" => "grid"))), "label.w-layout-toggle-button") !== nothing
        # test_num_queries: exact query counts aren't ported
        # test_empty_tag_filter_does_not_perform_id_filtering: ImagesFilterSet's query internals aren't ported
        # test_bulk_action_rendered: in cms_bulk_actions.jl
    end
    ia_block() do
        # test_usage_count_column
        s = ia_index_setup()
        ri_capture(() -> create(CT.VariousOnDeleteModel; protected_image = s.kitten))
        soup = ia_soup(ia_index(s.c, Dict("layout" => "list")))
        link = ia_select_one(soup, "a[href=\"$(ia_url("images_usage"; image_id = s.kitten.id))\"]")
        @test link !== nothing && ia_text(link) == "Used 1 time"
        link = ia_select_one(soup, "a[href=\"$(ia_url("images_usage"; image_id = s.puppy.id))\"]")
        @test link !== nothing && ia_text(link) == "Used 0 times"
    end
    ia_block() do
        # test_order_by_usage_count (without its query count)
        s = ia_index_setup()
        ri_capture() do
            create(CT.VariousOnDeleteModel; protected_image = s.kitten)
            create(CT.VariousOnDeleteModel; protected_image = s.kitten)
            create(CT.VariousOnDeleteModel; protected_image = s.puppy)
        end
        for layout in ["list", "grid"], (ordering, expected) in ["usage_count" => [s.puppy, s.kitten], "-usage_count" => [s.kitten, s.puppy]]
            r = ia_index(s.c, Dict("ordering" => ordering, "layout" => layout))
            @test r.status == 200
            @test (layout, ordering, collect(r.context["page_obj"].object_list)) == (layout, ordering, expected)
        end
        # test_filter_by_usage_count
        unused = ia_image(; title = "an abandoned toy", size = (1, 1))
        r = ia_index(s.c, Dict("usage_count_min" => "1"))
        @test r.status == 200 && Set(r.context["page_obj"].object_list) == Set([s.kitten, s.puppy])
        r = ia_index(s.c, Dict("usage_count_min" => "1", "usage_count_max" => "1"))
        @test r.status == 200 && collect(r.context["page_obj"].object_list) == [s.puppy]
        r = ia_index(s.c, Dict("usage_count_max" => "0"))
        @test r.status == 200 && collect(r.context["page_obj"].object_list) == [unused]
    end
    ia_block() do
        # test_pagination_preserves_other_params
        s = ia_index_setup()
        evil = ia_collection("Evil plans")
        for i in 1:65
            ia_image(; title = "Test image $i", size = (1, 1), collection = evil)
        end
        r = ia_index(s.c, Dict("collection_id" => evil.id, "p" => 2))
        @test r.status == 200
        @test occursin("?p=1&amp;collection_id=$(evil.id)", text(r)) || occursin("?collection_id=$(evil.id)&amp;p=1", text(r))
        @test occursin("?p=3&amp;collection_id=$(evil.id)", text(r)) || occursin("?collection_id=$(evil.id)&amp;p=3", text(r))
    end
    ia_block() do
        # test_default_entries_per_page (Image.objects.bulk_create: created one by one, each with its file)
        s = ia_index_setup()
        for i in 1:32
            ia_image(; title = "Test image $i", size = (1, 1))
        end
        override_settings(; WAGTAILIMAGES_INDEX_PAGE_SIZE = 15) do
            r = ia_index(s.c)
            @test r.status == 200 && length(r.context["page_obj"].object_list) == 15
        end
        # test_default_entries_per_page_uses_default
        r = ia_index(s.c)
        @test r.status == 200 && length(r.context["page_obj"].object_list) == 30
    end
    ia_block() do
        # test_collection_order
        s = ia_index_setup()
        ia_collection("Evil plans")
        ia_collection("Good plans")
        options = filter(o -> ia_attr(o, "value") != "", ia_select(ia_soup(ia_index(s.c)), "select[name=\"collection_id\"] option[value]"))
        @test [lstrip(ia_text(o), ['↳', ' ']) for o in options] == ["Root", "Evil plans", "Good plans"]
    end
    ia_block() do
        # test_collection_nesting
        s = ia_index_setup()
        ia_collection("Eviler plans"; parent = ia_collection("Evil plans"))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(ia_index(s.c)))
    end
    ia_block() do
        # test_edit_image_link_contains_next_url
        s = ia_index_setup()
        evil = ia_collection("Evil plans")
        image = ia_image(; title = "Test image", size = (1, 1), collection = evil)
        r = ia_index(s.c, Dict("collection_id" => evil.id))
        @test r.status == 200
        # (urllib.parse.quote(response._request.get_full_path()))
        next = ia_url("images_index") * "%3Fcollection_id%3D$(evil.id)"
        @test occursin(ia_url("images_edit"; image_id = image.id) * "?next=" * next, text(r))
    end
    ia_block() do
        # test_tags
        s = ia_index_setup()
        two = ia_image(; title = "Test image with two tags")
        Juango.add_tags!(two, "one", "two")
        r = ia_index(s.c)
        @test r.status == 200
        soup = ia_soup(r)
        @test isempty(ia_select(soup, "input[name=tag][checked]"))
        @test sort([ia_text(l) for l in ia_select(soup, "#id_tag label")]) == ["one", "two"]
    end
    ia_block() do
        # test_tag_filtering
        s = ia_index_setup()
        ia_image(; title = "Test image with no tags")
        one = ia_image(; title = "Test image with one tag")
        Juango.add_tags!(one, "one")
        two = ia_image(; title = "Test image with two tags")
        Juango.add_tags!(two, "one", "two")
        unrelated = ia_image(; title = "Test image with a different tag")
        Juango.add_tags!(unrelated, "unrelated")
        @test ia_index(s.c).context["page_obj"].paginator.count == 6
        @test ia_index(s.c, Dict("tag" => "one")).context["page_obj"].paginator.count == 2
        @test ia_index(s.c, Dict("tag" => "two")).context["page_obj"].paginator.count == 1
        r = ia_index(s.c, Dict("tag" => ["one", "unrelated"]))
        @test r.context["page_obj"].paginator.count == 3
        soup = ia_soup(r)
        @test sort([ia_text(l) for l in ia_select(soup, "#id_tag label") if ia_select_one(l, "input[checked]") !== nothing]) == ["one", "unrelated"]
        @test sort([ia_text(f; sep = " ") for f in ia_select(soup, "[data-w-active-filter-id=\"id_tag\"]")]) == ["Tag: one", "Tag: unrelated"]
    end
    ia_block() do
        # test_tag_filtering_preserves_other_params
        s = ia_index_setup()
        for i in 1:129
            image = ia_image(; title = "Test image $i", size = (1, 1))
            isodd(i) && Juango.add_tags!(image, "even")
        end
        r = ia_index(s.c, Dict("tag" => "even", "p" => 2))
        @test r.status == 200
        @test occursin("?p=1&amp;tag=even", text(r)) || occursin("?tag=even&amp;p=1", text(r))
        @test occursin("?p=3&amp;tag=even", text(r)) || occursin("?tag=even&amp;p=3", text(r))
    end
end

# TestBulkActionsColumn: in cms_bulk_actions.jl

# --- TestImageIndexViewSearch ------------------------------------------------------------------------------------------

"Wagtail's TestImageIndexViewSearch.setUp: two images, made in 2020 and 2022."
function ia_search_setup()
    s = ia_index_setup()
    s.kitten.created_at = DateTime(2020, 1, 1)
    save!(s.kitten)
    s.puppy.created_at = DateTime(2022, 2, 2)
    save!(s.puppy)
    s
end

@testset "wagtail test_admin_views: TestImageIndexViewSearch" begin
    ia_block() do
        s = ia_search_setup()
        # test_search
        r = ia_index(s.c, Dict("q" => "kitten"))
        @test r.status == 200 && r.context["query_string"] == "kitten"
        @test occursin("a cute kitten", text(r)) && !occursin("a cute puppy", text(r))
        # test_search_partial_match
        r = ia_index(s.c, Dict("q" => "kit"))
        @test r.status == 200 && r.context["query_string"] == "kit"
        @test occursin("a cute kitten", text(r)) && !occursin("a cute puppy", text(r))
        # (autocompleted, as Wagtail's generic index views: the beginning of a later word too)
        r = ia_index(s.c, Dict("q" => "cute kitt"))
        @test occursin("a cute kitten", text(r)) && !occursin("a cute puppy", text(r))
        # test_image_search_when_layout_is_list
        soup = ia_soup(ia_index(s.c, Dict("q" => "A", "layout" => "list")))
        @test ia_select_one(soup, "table.listing") !== nothing && ia_select_one(soup, "ul.listing.horiz.images") === nothing
        # test_image_search_when_layout_is_grid
        soup = ia_soup(ia_index(s.c, Dict("q" => "A", "layout" => "grid")))
        @test ia_select_one(soup, "table.listing") === nothing && ia_select_one(soup, "ul.listing.horiz.images") !== nothing
        # test_search_and_order_by_created_at
        old = ia_image(; title = "decades old cute tortoise", size = (1, 1))
        old.created_at = DateTime(2000, 1, 1)
        save!(old)
        r = ia_index(s.c, Dict("q" => "cute", "ordering" => "created_at"))
        @test r.status == 200 && r.context["query_string"] == "cute"
        @test collect(r.context["page_obj"].object_list) == [old, s.kitten, s.puppy]
        option = ia_select_one(ia_soup(r), "select[name=\"ordering\"] option[selected]")
        @test option !== nothing && ia_attr(option, "value") == "created_at" && ia_text(option) == "Oldest"
        # test_order_by_usage_count_disabled_when_searching
        create(CT.VariousOnDeleteModel; protected_image = s.kitten)
        create(CT.VariousOnDeleteModel; protected_image = s.kitten)
        create(CT.VariousOnDeleteModel; protected_image = s.puppy)
        r = ia_index(s.c, Dict("q" => "cute", "ordering" => "-usage_count", "layout" => "list"))
        @test r.status == 200
        @test collect(r.context["page_obj"].object_list)[1:2] == [s.puppy, s.kitten]     # (by -created_at: the tortoise is oldest)
        ths = ia_select(ia_soup(r), "table th")
        @test !isempty(ths) && ia_text(ths[end]) == "Usage" && ia_select_one(ths[end], "a") === nothing
    end
    ia_block() do
        # test_collection_query_search
        s = ia_search_setup()
        children = [ia_collection("Baker Collection"), ia_collection("Other Collection")]
        titles = ["Baker", "Other"]
        answers = Any[]
        for i in 0:9
            image = ia_image(; title = "$(titles[i % 2 + 1]) $i", size = (1, 1), collection = children[i % 2 + 1])
            i % 2 == 0 && push!(answers, image)
        end
        r = ia_index(s.c, Dict("q" => "Baker", "collection_id" => children[1].id))
        @test r.status == 200 && r.context["query_string"] == "Baker"
        @test Set(x.id for x in r.context["page_obj"].object_list) == Set(x.id for x in answers)
        @test all(i -> occursin("Baker $i", text(r)), 0:2:9)
        # (the add images button keeps the collection)
        @test occursin("<a href=\"$(ia_url("images_add_multiple"))?collection_id=$(children[1].id)\"", text(r))
    end
    ia_block() do
        # test_tag_filtering_with_search_term
        s = ia_search_setup()
        ia_image(; title = "Test image with no tags")
        one = ia_image(; title = "Test image with one tag")
        Juango.add_tags!(one, "one")
        two = ia_image(; title = "Test image with two tags")
        Juango.add_tags!(two, "one", "two")
        @test ia_index(s.c, Dict("tag" => "one", "q" => "test")).context["page_obj"].paginator.count == 2
    end
end

@testset "wagtail test_admin_views: TestImageListingResultsView" begin
    ia_block() do
        # test_search
        c, _ = ia_login()
        monster = ia_image(; title = "A scary monster")
        r = get(c, ia_url("images_index_results"); data = Dict("q" => "monster"))
        @test r.status == 200
        # ('next' on the edit link points back to the listing, not the results view)
        @test occursin("/admin/images/$(monster.id)/?next=/admin/images/%3Fq%3Dmonster", text(r))
    end
end

# --- TestImageAddView ------------------------------------------------------------------------------------------------

ia_add(c, data) = post(c, ia_url("images_add"), data)
const IA_BAD_FORMAT = "Not a supported image format. Supported formats: GIF, JPG, JPEG, PNG, WEBP."   # (Wagtail's has AVIF too: Juango can't decode it)

@testset "wagtail test_admin_views: TestImageAddView" begin
    ia_block() do
        c, _ = ia_login()
        # test_get
        r = get(c, ia_url("images_add"))
        @test r.status == 200 && "cms/admin/images/add.html" in r.templates
        # (only the root collection: no collection field)
        @test !occursin("<label class=\"w-field__label\" for=\"id_collection\" id=\"id_collection-label\">", text(r))
        @test occursin("enctype=\"multipart/form-data\"", text(r))
        # (draftail.js and the breadcrumbs aren't ported)
        form = ia_select_one(ia_soup(r), "main form")
        @test form !== nothing
        title_input = ia_select_one(form, "input[type=\"text\"][name=\"title\"]")
        @test title_input !== nothing && ia_attr(title_input, "id") == "id_title"
        file_input = ia_select_one(form, "input[type=\"file\"][name=\"file\"]")
        @test file_input !== nothing
        for (k, v) in ["data-controller" => "w-sync", "data-action" => "input->w-sync#apply", "data-w-sync-bubbles-param" => "true",
                       "data-w-sync-name-value" => "wagtail:images-upload", "data-w-sync-normalize-value" => "true",
                       "data-w-sync-target-value" => "#id_title"]
            @test (k, ia_attr(file_input, k)) == (k, v)
        end
        # test_add
        r = ia_add(c, Dict("title" => "Test image", "file" => ia_upload("test.png", ia_png_bytes())))
        @test ia_redirects(r, ia_url("images_index"))
        images = filter(objects(Image); title = "Test image")
        @test count(images) == 1
        image = first(images)
        @test image.width == 640 && image.height == 480
        @test image.file_size !== nothing && image.file_size > 0 && !isempty(image.file_hash)
        @test image.collection_id == ia_root_collection().id
        # test_add_svg_denied
        r = ia_add(c, Dict("title" => "Test image", "file" => ia_upload("test.svg", ia_svg_bytes(); content_type = "text/html")))
        @test r.status == 200 && ia_errors(r.context["form"], "file") == [IA_BAD_FORMAT]
        # test_add_no_file_selected
        r = ia_add(c, Dict("title" => "Test image"))
        @test r.status == 200 && "cms/admin/images/add.html" in r.templates
        @test ia_errors(r.context["form"], "file") == ["This field is required."]
        # test_add_too_large_file
        content = ia_png_bytes()
        override_settings(; WAGTAILIMAGES_MAX_UPLOAD_SIZE = 1) do
            r = ia_add(c, Dict("title" => "Test image", "file" => ia_upload("test.png", content)))
            @test r.status == 200 && "cms/admin/images/add.html" in r.templates
            @test ia_errors(r.context["form"], "file") ==
                  ["This file is too big ($(ia_filesizeformat(length(content)))). Maximum filesize $(ia_filesizeformat(1))."]
        end
        # test_add_too_many_pixels
        override_settings(; WAGTAILIMAGES_MAX_IMAGE_PIXELS = 1) do
            r = ia_add(c, Dict("title" => "Test image", "file" => ia_upload("test.png", content)))
            @test r.status == 200 && "cms/admin/images/add.html" in r.templates
            @test ia_errors(r.context["form"], "file") == ["This file has too many pixels (307200). Maximum pixels 1."]
        end
        # test_add_pillow_too_many_pixels: Pillow's own decompression-bomb limits (Juango's codecs have only Wagtail's)
        # test_add_temporary_uploaded_file: no uploads spooled to disk (TemporaryUploadedFile) in Juango
        # test_add_with_external_file_storage: no external storage (DummyExternalStorage)
        # test_get_with_custom_image_model, test_unique_together_validation_error: no custom image models
    end
    ia_block() do
        # test_add_svg
        c, _ = ia_login()
        override_settings(; WAGTAILIMAGES_EXTENSIONS = ["svg"]) do
            r = ia_add(c, Dict("title" => "Test image", "file" => ia_upload("test.svg", ia_svg_bytes(); content_type = "text/html")))
            @test ia_redirects(r, ia_url("images_index"))
            @test count(filter(objects(Image); title = "Test image")) == 1
        end
    end
    ia_block() do
        c, _ = ia_login()
        # test_get_with_collections
        evil = ia_collection("Evil plans")
        r = get(c, ia_url("images_add"))
        @test r.status == 200 && "cms/admin/images/add.html" in r.templates
        @test occursin("<label class=\"w-field__label\" for=\"id_collection\" id=\"id_collection-label\">", text(r))
        @test occursin("Evil plans", text(r))
        # test_add_with_collections
        r = ia_add(c, Dict("title" => "Test image", "file" => ia_upload("test.png", ia_png_bytes()), "collection" => evil.id))
        @test ia_redirects(r, ia_url("images_index"))
        images = filter(objects(Image); title = "Test image")
        @test count(images) == 1 && first(images).collection_id == evil.id
        # test_add_with_selected_collection
        travel = ia_collection("Travel pics")
        r = get(c, ia_url("images_add_multiple") * "?collection_id=$(travel.id)")
        @test r.status == 200 && occursin("option value=\"$(travel.id)\" selected", text(r))
        # test_get_with_collection_nesting
        ia_collection("Eviler plans"; parent = evil)
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(get(c, ia_url("images_add"))))
    end
end

"Wagtail's setUp of the views' tests with limited collection permissions: \"moriarty\" may add images to Evil plans only."
function ia_conspirator_setup()
    evil = ia_collection("Evil plans")
    conspirators = ia_group("Evil conspirators"; perms = ["access_admin"])
    grant_collection_permission!(conspirators, evil, "add_image")
    user = ia_user("moriarty"; groups = [conspirators])
    (; c = ia_client(user), evil, user)
end

@testset "wagtail test_admin_views: TestImageAddViewWithLimitedCollectionPermissions" begin
    ia_block() do
        s = ia_conspirator_setup()
        # test_get
        r = get(s.c, ia_url("images_add"))
        @test r.status == 200 && "cms/admin/images/add.html" in r.templates
        @test !occursin("<label class=\"w-field__label\" for=\"id_collection\" id=\"id_collection-label\">", text(r))
        # test_add
        r = ia_add(s.c, Dict("title" => "Test image", "file" => ia_upload("test.png", ia_png_bytes())))
        @test ia_redirects(r, ia_url("images_index"))
        # (in Evil plans, the only collection the user may add to, though the form has no collection field)
        @test exists(filter(objects(Image); title = "Test image"))
        @test get(objects(Image); title = "Test image").collection_id == s.evil.id
        # test_get_with_collection_nesting
        ia_collection("Eviler plans"; parent = s.evil)
        r = get(s.c, ia_url("images_add"))
        @test r.status == 200
        @test occursin("<label class=\"w-field__label\" for=\"id_collection\" id=\"id_collection-label\">", text(r))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(r))
    end
end

# --- TestImageEditView -----------------------------------------------------------------------------------------------

ia_edit_url(img) = ia_url("images_edit"; image_id = img.id)
ia_storage(img) = img.file.storage
ia_content(f) = read(f)

@testset "wagtail test_admin_views: TestImageEditView" begin
    ia_block() do
        c, user = ia_login()
        image = ia_image()
        # test_simple
        r = get(c, ia_edit_url(image))
        @test r.status == 200 && "cms/admin/images/edit.html" in r.templates
        @test occursin("enctype=\"multipart/form-data\"", text(r))
        # (draftail.js and the breadcrumbs aren't ported)
        # test_with_usage_count
        r = get(c, ia_edit_url(image))
        @test r.status == 200 && "cms/admin/images/edit.html" in r.templates
        @test occursin("Used 0 times", text(r)) && occursin("/admin/images/usage/$(image.id)/", text(r))
        # test_simple_with_external_storage: no external storage
        # test_edit
        r = post(c, ia_edit_url(image), Dict("title" => "Edited"))
        @test ia_redirects(r, ia_url("images_index"))
        @test ia_reload(image).title == "Edited"
        @test get_edit_url(AdminURLFinder(user), image) == "/admin/images/$(image.id)/"
        # test_edit_with_new_image_file
        image = ia_reload(image)
        image.file_size = 100000
        image.file_hash = "abcedf"
        save!(image)
        r = post(c, ia_edit_url(image), Dict("title" => "Edited", "file" => ia_upload("new.png", ia_png_bytes())))
        @test ia_redirects(r, ia_url("images_index"))
        image = ia_reload(image)
        @test image.file_size != 100000 && image.file_hash != "abcedf"
        # test_edit_with_new_image_file_and_external_storage: no external storage
        # test_with_missing_image_file
        missing_ = ia_image()
        Juango.delete_file(ia_storage(missing_), missing_.file.name)
        r = get(c, ia_edit_url(missing_))
        @test r.status == 200 && "cms/admin/images/edit.html" in r.templates
        # test_get_missing_file_displays_warning_with_default_storage (the custom storage case: no external storage)
        image2 = ia_image()
        Juango.delete_file(ia_storage(image2), image2.file.name)
        r = get(c, ia_edit_url(image2))
        @test r.status == 200 && "cms/admin/images/edit.html" in r.templates && occursin("File not found", text(r))
        # test_unique_together_validation_error: no custom image models
    end
    ia_block() do
        c, _ = ia_login()
        image = ia_image()
        # test_simple_with_collection_nesting
        evil = ia_collection("Evil plans")
        ia_collection("Eviler plans"; parent = evil)
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(get(c, ia_edit_url(image))))
        # test_next_url_is_present_in_edit_form
        image = ia_image(; size = (1, 1), collection = evil)
        expected_next = ia_url("images_index") * "?collection_id=$(evil.id)"
        r = get(c, ia_edit_url(image); data = Dict("next" => expected_next))
        @test r.status == 200 && occursin("<input type=\"hidden\" value=\"$expected_next\" name=\"next\">", text(r))
        # test_edit_with_next_url
        r = post(c, ia_edit_url(image), Dict("title" => "Edited", "collection" => evil.id, "next" => expected_next))
        @test ia_redirects(r, expected_next)
        @test ia_reload(image).title == "Edited"
    end
    ia_block() do
        # test_edit_with_limited_permissions
        c, user = ia_login()
        image = ia_image()
        ia_demote!(user)
        r = post(c, ia_edit_url(image), Dict("title" => "Edited"))
        @test r.status == 302
        @test get_edit_url(AdminURLFinder(user), image) === nothing
    end
    ia_block() do
        c, _ = ia_login()
        image = ia_image()
        storage = ia_storage(image)
        # test_reupload_same_name (a new file of the same name gets another name: no stale caches)
        old_name, old_size, old_data = image.file.name, image.file_size, ia_content(image.file)
        old_rendition = JuangoCMS.get_rendition(image, "fill-5x5")
        old_rendition_data = ia_content(old_rendition.file)
        new_name = JuangoCMS.image_filename(image)
        new_bytes = ia_png_bytes(; colour = "red")
        r = post(c, ia_edit_url(image), Dict("title" => image.title, "file" => ia_upload(new_name, new_bytes)))
        @test ia_redirects(r, ia_url("images_index"))
        image = ia_reload(image)
        @test !Juango.exists(storage, old_name) && Juango.exists(storage, image.file.name)
        @test image.file.name != "original_images/" * new_name
        @test image.file_size != old_size && image.file_size == length(new_bytes)
        @test ia_content(image.file) != old_data
        new_rendition = JuangoCMS.get_rendition(image, "fill-5x5")
        @test old_rendition.file.name != new_rendition.file.name && ia_content(new_rendition.file) != old_rendition_data
        @test !exists(filter(objects(Rendition); id = old_rendition.id))
        # test_reupload_different_name
        old_name, old_size, old_data = image.file.name, image.file_size, ia_content(image.file)
        old_rendition = JuangoCMS.get_rendition(image, "fill-5x5")
        old_rendition_data = ia_content(old_rendition.file)
        new_bytes = ia_png_bytes(; colour = "white")
        r = post(c, ia_edit_url(image), Dict("title" => image.title, "file" => ia_upload("test_reupload_different_name.png", new_bytes)))
        @test ia_redirects(r, ia_url("images_index"))
        image = ia_reload(image)
        @test !Juango.exists(storage, old_name) && Juango.exists(storage, image.file.name)
        @test image.file.name == "original_images/test_reupload_different_name.png"
        @test image.file_size != old_size && image.file_size == length(new_bytes)
        @test ia_content(image.file) != old_data
        new_rendition = JuangoCMS.get_rendition(image, "fill-5x5")
        @test old_rendition.file.name != new_rendition.file.name && ia_content(new_rendition.file) != old_rendition_data
        @test !exists(filter(objects(Rendition); id = old_rendition.id))
    end
    ia_block() do
        # test_no_thousand_separators_in_focal_point_editor
        c, _ = ia_login()
        override_settings(; USE_THOUSAND_SEPARATOR = true) do
            large = ia_image(; size = (3840, 2160), focal_point_x = 2048, focal_point_y = 1001, focal_point_width = 1009, focal_point_height = 1002)
            r = get(c, ia_edit_url(large))
            for s in ["data-original-width=\"3840\"", "data-focal-point-x=\"2048\"", "data-focal-point-y=\"1001\"",
                      "data-focal-point-width=\"1009\"", "data-focal-point-height=\"1002\""]
                @test (s, occursin(s, text(r))) == (s, true)
            end
        end
    end
end

# TestImageEditViewWithCustomImageModel: no custom image models

# --- TestImageDeleteView ---------------------------------------------------------------------------------------------

@testset "wagtail test_admin_views: TestImageDeleteView" begin
    ia_block() do
        c, user = ia_login()
        image = ia_image()
        delete_url = ia_url("images_delete"; image_id = image.id)
        # test_simple
        r = get(c, delete_url)
        @test r.status == 200 && "cms/admin/images/confirm_delete.html" in r.templates
        @test "cms/admin/shared/usage_summary.html" in r.templates
        @test !occursin("One or more references to this image prevent it from being deleted.", text(r))
        @test occursin("Yes, delete", text(r)) && occursin("No, don't delete", text(r))
        @test occursin("<form action=\"$delete_url\" method=\"POST\">", text(r))
        # test_usage_link
        @test occursin("This image is referenced 0 times", text(r)) && occursin("/admin/images/usage/$(image.id)/", text(r))
        # test_delete
        r = post(c, delete_url; follow = true)
        @test r.context["__redirect_chain__"] == [(ia_url("images_index"), 302)] && r.status == 200
        @test count(filter(objects(Image); title = "Test image")) == 0
        # (Wagtail's message is stored HTML-escaped, Juango's as text, escaped where it's shown)
        @test [strip(string(m)) for m in r.context["messages"]] == ["Image 'Test image' deleted."]
        # test_delete_with_limited_permissions
        image = ia_image()
        ia_demote!(user)
        r = post(c, ia_url("images_delete"; image_id = image.id))
        @test r.status == 302
    end
    ia_block() do
        c, user = ia_login()
        image = ia_image()
        delete_url = ia_url("images_delete"; image_id = image.id)
        ri_capture(() -> create(CT.VariousOnDeleteModel; protected_image = image))
        # test_delete_get_with_protected_reference
        r = get(c, delete_url)
        @test r.status == 200 && "cms/admin/images/confirm_delete.html" in r.templates
        @test "cms/admin/shared/usage_summary.html" in r.templates
        @test occursin(ia_url("images_usage"; image_id = image.id) * "?describe_on_delete=1", text(r))
        @test occursin("One or more references to this image prevent it from being deleted.", text(r))
        @test !occursin("Are you sure you want to delete this image?", text(r))
        @test !occursin("Yes, delete", text(r)) && !occursin("No, don't delete", text(r))
        @test !occursin("<form action=\"$delete_url\" method=\"POST\">", text(r))
        # test_delete_post_with_protected_reference
        @test ia_redirects(post(c, delete_url), ia_url("home"))
        @test exists(filter(objects(Image); id = image.id))
    end
end

# --- TestUsage -------------------------------------------------------------------------------------------------------

"TestUsage's Christmas: an event page under the home page with `image` as its feed image."
ia_christmas(image) = ri_capture(() -> add_child!(get(objects(Page); slug = "home"),
    CT.EventPage(; title = "Christmas", slug = "christmas", feed_image = image, date_from = today(), audience = "private",
                 location = "Test", cost = "Test")))

@testset "wagtail test_admin_views: TestUsage" begin
    ia_block() do
        c, user = ia_login()
        image = ia_image()
        usage_url = ia_url("images_usage"; image_id = image.id)
        # test_usage_page_no_usage
        @test !occursin("<table class=\"listing\">", text(get(c, usage_url)))
        # test_usage_no_tags
        ri_capture() do
            Juango.add_tags!(image, "illustration")
            save!(image)
        end
        @test !occursin("<table class=\"listing\">", text(get(c, usage_url)))
        # test_usage_page
        ia_christmas(image)
        r = get(c, usage_url)
        @test occursin("Christmas", text(r)) && occursin("<table class=\"listing\">", text(r))
        @test occursin("<td>Event page</td>", text(r))
        # test_usage_page_with_only_change_permission
        changers = ia_group("Image changers")
        create(GroupCollectionPermission; group = changers, collection = ia_root_collection(), permission = ia_perm("change_image"))
        u = ia_user("changeonly"; groups = (changers,), perms = ("access_admin",))
        r = get(ia_client(u), usage_url)
        @test r.status == 200
        @test !occursin("Christmas", text(r)) && occursin("(Private page)", text(r)) && occursin("<td>Event page</td>", text(r))
        # test_usage_page_without_change_permission
        adders = ia_group("Image adders")
        create(GroupCollectionPermission; group = adders, collection = ia_root_collection(), permission = ia_perm("add_image"))
        u = ia_user("addonly"; groups = (adders,), perms = ("access_admin",))
        @test get(ia_client(u), usage_url).status == 302
    end
end

# --- TestImageChooserView --------------------------------------------------------------------------------------------

ia_chooser(c, params = Dict{String,Any}()) = get(c, ia_url("image_chooser"); data = params)

@testset "wagtail test_admin_views: TestImageChooserView" begin
    ia_block() do
        c, user = ia_login()
        # test_simple
        r = ia_chooser(c)
        @test r.status == 200
        j = ia_json(r)
        @test j["step"] == "choose" && "cms/admin/images/chooser/chooser.html" in r.templates
        # (draftail.js isn't ported; the upload's accept attribute is Juango's formats': no image/avif)
        soup = ia_soup(j["html"])
        @test ia_attr(ia_select_one(soup, "input[type=\"file\"]"), "accept") == "image/*"
        form = ia_select_one(soup, "form[data-chooser-modal-creation-form]")
        @test form !== nothing
        title_input = ia_select_one(form, "input[type=\"text\"][name=\"image-chooser-upload-title\"]")
        @test title_input !== nothing && ia_attr(title_input, "id") == "id_image-chooser-upload-title"
        file_input = ia_select_one(form, "input[type=\"file\"][name=\"image-chooser-upload-file\"]")
        @test file_input !== nothing
        for (k, v) in ["data-controller" => "w-sync", "data-action" => "input->w-sync#apply", "data-w-sync-bubbles-param" => "true",
                       "data-w-sync-name-value" => "wagtail:images-upload", "data-w-sync-normalize-value" => "true",
                       "data-w-sync-target-value" => "#id_image-chooser-upload-title"]
            @test (k, ia_attr(file_input, k)) == (k, v)
        end
        # test_upload_field_accepts_heic
        override_settings(; WAGTAILIMAGES_EXTENSIONS = ["gif", "jpg", "jpeg", "png", "webp", "avif", "heic"]) do
            r = ia_chooser(c)
            @test r.status == 200 && ia_json(r)["step"] == "choose" && "cms/admin/images/chooser/chooser.html" in r.templates
            @test ia_attr(ia_select_one(ia_soup(ia_json(r)["html"]), "input[type=\"file\"]"), "accept") == "image/*, image/heic, image/avif"
        end
        # test_upload_field_without_avif
        override_settings(; WAGTAILIMAGES_EXTENSIONS = ["gif", "jpg", "jpeg", "png", "webp"]) do
            r = ia_chooser(c)
            @test r.status == 200 && ia_json(r)["step"] == "choose" && "cms/admin/images/chooser/chooser.html" in r.templates
            @test ia_attr(ia_select_one(ia_soup(ia_json(r)["html"]), "input[type=\"file\"]"), "accept") == "image/*"
        end
        # test_search
        r = ia_chooser(c, Dict("q" => "Hello"))
        @test r.status == 200 && r.context["search_query"] == "Hello"
        # test_pagination
        @test ia_chooser(c, Dict("p" => 1)).status == 200
        @test ia_chooser(c, Dict("p" => 9999)).status == 404
        # test_with_custom_image_model: no custom image models
        # test_num_queries: exact query counts aren't ported
    end
    ia_block() do
        # test_simple_with_collection_nesting
        c, _ = ia_login()
        ia_collection("Eviler plans"; parent = ia_collection("Evil plans"))
        @test occursin("&nbsp;&nbsp;&nbsp;&nbsp;&#x21b3 Eviler plans", text(ia_chooser(c)))
    end
    ia_block() do
        # test_choose_permissions
        bakers = ia_group("Bakers"; perms = ["access_admin"])
        root = ia_root_collection()
        bakery = ia_collection("Bakery")
        grant_collection_permission!(bakers, bakery, "choose_image")
        office = ia_collection("Office")
        baker = ia_user("baker"; groups = [bakers])
        c = ia_client(baker)
        sweet_buns = ia_image(; title = "SweetBuns.jpg", collection = bakery)
        poster = ia_image(; title = "PromotionalPoster.jpg", collection = office)
        r = ia_chooser(c)
        @test r.status == 200 && "cms/admin/images/chooser/chooser.html" in r.templates
        @test occursin(sweet_buns.title, text(r)) && !occursin(poster.title, text(r))
        # (one collection the baker may choose from: no collection filter)
        @test !occursin("Collection", text(r))
        grant_collection_permission!(get(objects(Juango.Group); name = "cmstest Bakers"), get(objects(Collection); name = "Office"), "choose_image")
        r = ia_chooser(c)
        @test r.status == 200 && "cms/admin/images/chooser/chooser.html" in r.templates
        @test occursin(sweet_buns.title, text(r)) && occursin(poster.title, text(r))
        @test occursin("Collection", text(r))
    end
    ia_block() do
        # test_chooser_page_size (Image.objects.bulk_create: created one by one)
        c, _ = ia_login()
        for i in 1:11
            ia_image(; title = "Test image $i", size = (1, 1))
        end
        override_settings(; WAGTAILIMAGES_CHOOSER_PAGE_SIZE = 4) do
            r = ia_chooser(c)
            @test r.status == 200 && occursin("Page 1 of 3", text(r))
        end
    end
    ia_block() do
        # test_filter_by_tag
        c, _ = ia_login()
        for i in 0:9
            image = ia_image(; title = "Test image $i is even better than the last one")
            iseven(i) && Juango.add_tags!(image, "even")
        end
        r = ia_chooser(c, Dict("tag" => "even"))
        @test r.status == 200
        @test occursin("Test image 2 is even better", text(r)) && !occursin("Test image 3 is even better", text(r))
    end
    ia_block() do
        # test_construct_queryset_hook_browse
        c, user = ia_login()
        image = ia_image(; title = "Test image shown", uploaded_by_user = user)
        ia_image(; title = "Test image not shown")
        r = with_hook("construct_image_chooser_queryset", (images, request) -> filter(images; uploaded_by_user = user.id)) do
            ia_chooser(c)
        end
        @test length(r.context["results"]) == 1 && r.context["results"][1] == image
    end
    ia_block() do
        # test_list_mode (without its query count)
        c, user = ia_login()
        image = ia_image(; title = "Test image", uploaded_by_user = user)
        ri_capture(() -> create(CT.VariousOnDeleteModel; protected_image = image))
        r = ia_chooser(c, Dict("layout" => "list"))
        @test r.status == 200
        j = ia_json(r)
        @test j["step"] == "choose" && "cms/admin/images/chooser/chooser.html" in r.templates
        table = ia_select_one(ia_soup(j["html"]), "table")
        @test table !== nothing
        @test [ia_text(th) for th in ia_select(table, "th")] == ["Preview", "Title", "Collection", "Created", "Usage"]
        @test [ia_text(td; sep = "\n") for td in ia_select(table, "td")] == ["", "Test image\n$(JuangoCMS.image_filename(image))", "Root", "Just now", "Used 1 time"]
    end
end

@testset "wagtail test_admin_views: TestImageChooserViewSearch" begin
    ia_block() do
        # test_construct_queryset_hook_search
        c, user = ia_login()
        image = ia_image(; title = "Test image shown", uploaded_by_user = user)
        ia_image(; title = "Test image not shown")
        r = with_hook("construct_image_chooser_queryset", (images, request) -> filter(images; uploaded_by_user = user.id)) do
            ia_chooser(c, Dict("q" => "Test"))
        end
        @test length(r.context["results"]) == 1 && r.context["results"][1] == image
    end
end

"Wagtail's TestImageChooserLimitedPermissionsMixin: a superuser, and a user who may choose images in one collection."
function ia_limited_setup()
    superuser = ia_user("superuser"; superuser = true)
    limited_group = ia_group("Limited access"; perms = ["access_admin"])
    limited_collection = ia_collection("Limited collection")
    grant_collection_permission!(limited_group, limited_collection, "choose_image")
    limited_user = ia_user("limited_user"; groups = [limited_group])
    (; superuser, limited_collection, limited_user)
end

@testset "wagtail test_admin_views: TestImageChooserChosenView" begin
    ia_block() do
        s = ia_limited_setup()
        image = ia_image(; title = "Test image", description = "Test description")
        chosen(c, id, params = Dict{String,Any}()) = get(c, ia_url("image_chosen"; image_id = id); data = params)
        # test_simple
        c = ia_client(s.superuser)
        r = chosen(c, image.id)
        @test r.status == 200
        j = ia_json(r)
        @test j["step"] == "chosen" && j["result"]["title"] == "Test image"
        @test Set(keys(j["result"]["preview"])) == Set(["url", "width", "height"])
        @test j["result"]["default_alt_text"] == "Test description"
        # test_with_multiple_flag (a list of one)
        r = chosen(c, image.id, Dict("multiple" => 1))
        @test r.status == 200
        j = ia_json(r)
        @test j["step"] == "chosen" && length(j["result"]) == 1 && j["result"][1]["title"] == "Test image"
        @test Set(keys(j["result"][1]["preview"])) == Set(["url", "width", "height"])
        @test j["result"][1]["default_alt_text"] == "Test description"
        # test_get_with_limited_collection_access
        c = ia_client(s.limited_user)
        accessible = ia_image(; title = "Accessible image", description = "Test description", collection = s.limited_collection)
        r = chosen(c, image.id)
        @test r.status == 302 && ia_denied(c, r)
        r = chosen(c, accessible.id)
        @test r.status == 200 && occursin(accessible.title, text(r))
    end
end

@testset "wagtail test_admin_views: TestImageChooserChosenMultipleView" begin
    ia_block() do
        s = ia_limited_setup()
        image1 = ia_image(; title = "Test image", description = "Test description")
        image2 = ia_image(; title = "Another test image", description = "Another test description", collection = s.limited_collection)
        ia_image(; title = "Unchosen test image", description = "Unchosen test description")
        chosen_url = ia_url("image_chosen_multiple")
        # test_get
        r = get(ia_client(s.superuser), "$chosen_url?id=$(image1.id)&id=$(image2.id)")
        @test r.status == 200
        j = ia_json(r)
        @test j["step"] == "chosen" && length(j["result"]) == 2
        @test Set(x["title"] for x in j["result"]) == Set(["Test image", "Another test image"])
        @test Set(x["default_alt_text"] for x in j["result"]) == Set(["Test description", "Another test description"])
        # test_get_with_limited_collection_access
        r = get(ia_client(s.limited_user), "$chosen_url?id=$(image1.id)&id=$(image2.id)")
        @test r.status == 200
        j = ia_json(r)
        @test j["step"] == "chosen" && length(j["result"]) == 1
        @test j["result"][1]["title"] == "Another test image" && j["result"][1]["default_alt_text"] == "Another test description"
    end
end

@testset "wagtail test_admin_views: TestImageChooserSelectFormatView" begin
    ia_block() do
        s = ia_limited_setup()
        image = ia_image(; title = "Test image")
        sf_url(id) = ia_url("image_select_format"; image_id = id)
        # (Django's test client sends False and True as "False" and "True")
        sf_data(alt, decorative) = Dict("image-chooser-insertion-format" => "left", "image-chooser-insertion-image_is_decorative" => decorative,
                                        "image-chooser-insertion-alt_text" => alt)
        c = ia_client(s.superuser)
        # test_simple
        r = get(c, sf_url(image.id))
        @test r.status == 200 && ia_json(r)["step"] == "select_format" && "cms/admin/images/chooser/select_format.html" in r.templates
        # test_with_edit_params
        r = get(c, sf_url(image.id); data = Dict("alt_text" => "some previous alt text"))
        @test r.status == 200 && occursin("value=\\\"some previous alt text\\\"", text(r))
        @test !occursin("id=\\\"id_image-chooser-insertion-image_is_decorative\\\" checked", text(r))
        # test_with_edit_params_no_alt_text_marks_as_decorative
        r = get(c, sf_url(image.id); data = Dict("alt_text" => ""))
        @test r.status == 200 && occursin("id=\\\"id_image-chooser-insertion-image_is_decorative\\\" checked", text(r))
        # test_post_response
        r = post(c, sf_url(image.id), sf_data("Arthur \"two sheds\" Jackson", "False"))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        j = ia_json(r)
        @test j["step"] == "chosen"
        result = j["result"]
        @test result["id"] == string(image.id) && result["title"] == "Test image" && result["format"] == "left"
        @test result["alt"] == "Arthur \"two sheds\" Jackson"
        @test occursin("alt=\"Arthur &quot;two sheds&quot; Jackson\"", result["html"])
        # test_post_response_image_is_decorative_discards_alt_text
        result = ia_json(post(c, sf_url(image.id), sf_data("Arthur \"two sheds\" Jackson", "True")))["result"]
        @test result["alt"] == "" && occursin("alt=\"\"", result["html"])
        # test_post_response_image_is_not_decorative_missing_alt_text
        j = ia_json(post(c, sf_url(image.id), sf_data("", "False")))
        @test occursin("Please add some alt text for your image or mark it as decorative", j["html"])
        # test_get_with_limited_collection_access
        c = ia_client(s.limited_user)
        accessible = ia_image(; title = "Accessible image", description = "Test description", collection = s.limited_collection)
        r = get(c, sf_url(image.id))
        @test r.status == 302 && ia_denied(c, r)
        r = get(c, sf_url(accessible.id))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        # test_post_with_limited_collection_access
        r = post(c, sf_url(image.id), sf_data("Arthur \"two sheds\" Jackson", "False"))
        @test r.status == 302 && ia_denied(c, r)
        r = post(c, sf_url(accessible.id), sf_data("Arthur \"two sheds\" Jackson", "False"))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
    end
end

# --- TestImageChooserUploadView --------------------------------------------------------------------------------------

ia_chooser_upload(c, data; query = "") = post(c, ia_url("image_chooser_upload") * query, data)
const IA_CREATION_FORM = "cms/admin/images/chooser/creation_form.html"   # (Wagtail's wagtailadmin/generic/chooser/creation_form.html)

@testset "wagtail test_admin_views: TestImageChooserUploadView" begin
    ia_block() do
        c, _ = ia_login()
        # test_simple
        r = get(c, ia_url("image_chooser_upload"))
        @test r.status == 200 && IA_CREATION_FORM in r.templates && ia_json(r)["step"] == "reshow_creation_form"
        # test_upload
        r = ia_chooser_upload(c, Dict("image-chooser-upload-title" => "Test image",
                                      "image-chooser-upload-file" => ia_upload("test.png", ia_png_bytes())))
        @test r.status == 200
        images = filter(objects(Image); title = "Test image")
        @test count(images) == 1
        image = first(images)
        @test image.width == 640 && image.height == 480 && image.file_size > 0 && !isempty(image.file_hash)
        # test_upload_no_file_selected
        r = ia_chooser_upload(c, Dict("image-chooser-upload-title" => "Test image"))
        @test r.status == 200 && IA_CREATION_FORM in r.templates
        @test ia_errors(r.context["form"], "file") == ["This field is required."]
        # test_select_format_flag_after_upload_form_error
        submit_url = ia_url("image_chooser_upload") * "?select_format=true"
        r = ia_chooser_upload(c, Dict("image-chooser-upload-title" => "Test image",
                                      "image-chooser-upload-file" => ia_upload("not_an_image.txt", "this is not an image")); query = "?select_format=true")
        @test r.status == 200 && IA_CREATION_FORM in r.templates
        @test ia_errors(r.context["form"], "file") == ["Upload a valid image. The file you uploaded was either not an image or a corrupted image."]
        # (the HTML is in a JSON string: its quotes are escaped)
        @test occursin("action=\\\"$submit_url\\\"", text(r))
        # test_select_format_flag_after_upload_form_error_bad_extension
        r = ia_chooser_upload(c, Dict("image-chooser-upload-title" => "accidental markdown extension",
                                      "image-chooser-upload-file" => ia_upload("not-an-image.md", ia_png_bytes())); query = "?select_format=true")
        @test r.status == 200 && IA_CREATION_FORM in r.templates
        @test ia_errors(r.context["form"], "file") == [IA_BAD_FORMAT]
        @test occursin("action=\\\"$submit_url\\\"", text(r))
        # test_upload_with_external_storage: no external storage
        # test_unique_together_validation: no custom image models
    end
    ia_block() do
        # test_upload_duplicate
        c, _ = ia_login()
        post_image(title = "Test image") = ia_chooser_upload(c, Dict("image-chooser-upload-title" => title,
                                                                    "image-chooser-upload-file" => ia_upload("test.png", ia_png_bytes())))
        post_image()
        r = post_image("Test duplicate image")
        @test r.status == 200 && "cms/admin/images/chooser/confirm_duplicate_upload.html" in r.templates
        new_image = get(objects(Image); title = "Test duplicate image")
        existing = get(objects(Image); title = "Test image")
        @test r.context["new_image"] == new_image && r.context["existing_image"] == existing
        @test r.context["confirm_duplicate_upload_action"] == ia_url("image_chosen"; image_id = new_image.id)
        @test r.context["cancel_duplicate_upload_action"] ==
              ia_url("images_delete"; image_id = new_image.id) * "?" * ia_urlencode("next", ia_url("image_chosen"; image_id = existing.id))
        @test ia_json(r)["step"] == "duplicate_found"
    end
    ia_block() do
        # test_upload_duplicate_select_format
        c, _ = ia_login()
        post_image(title = "Test image") = ia_chooser_upload(c, Dict("image-chooser-upload-title" => title,
                                                                    "image-chooser-upload-file" => ia_upload("test.png", ia_png_bytes()));
                                                             query = "?select_format=true")
        post_image()
        r = post_image("Test duplicate image")
        @test r.status == 200
        new_image = get(objects(Image); title = "Test duplicate image")
        existing = get(objects(Image); title = "Test image")
        @test r.context["confirm_duplicate_upload_action"] == ia_url("image_select_format"; image_id = new_image.id) * "?select_format=true"
        @test r.context["cancel_duplicate_upload_action"] ==
              ia_url("images_delete"; image_id = new_image.id) * "?" *
              ia_urlencode("next", ia_url("image_select_format"; image_id = existing.id) * "?select_format=true")
        @test ia_json(r)["step"] == "duplicate_found"
    end
end

@testset "wagtail test_admin_views: TestImageChooserUploadViewWithLimitedPermissions" begin
    ia_block() do
        s = ia_conspirator_setup()
        # test_get
        r = get(s.c, ia_url("image_chooser_upload"))
        @test r.status == 200 && IA_CREATION_FORM in r.templates
        @test !occursin("<label class=\"w-field__label\" for=\"id_collection\" id=\"id_collection-label\">", text(r))
        # test_get_chooser
        r = get(s.c, ia_url("image_chooser"))
        @test r.status == 200 && "cms/admin/images/chooser/chooser.html" in r.templates
        @test !occursin("<label class=\"w-field__label\" for=\"id_collection\" id=\"id_collection-label\">", text(r))
        # test_add
        r = ia_chooser_upload(s.c, Dict("image-chooser-upload-title" => "Test image",
                                        "image-chooser-upload-file" => ia_upload("test.png", ia_png_bytes())))
        @test r.status == 200
        @test count(filter(objects(Image); title = "Test image")) == 1
        # (in Evil plans, though the form has no collection field)
        @test get(objects(Image); title = "Test image").collection_id == s.evil.id
    end
end

# --- TestMultipleImageUploader ---------------------------------------------------------------------------------------

ia_add_multiple(c, data; kw...) = post(c, ia_url("images_add_multiple"), data; kw...)
const IA_MULTI_EDIT_FORM = "cms/admin/images/multiple/edit_form.html"   # (Wagtail's wagtailadmin/generic/multiple_upload/edit_form.html)

@testset "wagtail test_admin_views: TestMultipleImageUploader" begin
    ia_block() do
        c, user = ia_login()
        image = ia_image(; title = "Test image")
        # test_add (its accept attribute is Juango's formats': no image/avif; draftail.js and the breadcrumbs aren't ported)
        r = get(c, ia_url("images_add_multiple"))
        @test r.status == 200 && "cms/admin/images/multiple/add.html" in r.templates
        @test ia_attr(ia_select_one(ia_soup(r), "input[type='file'][multiple]"), "accept") == "image/*"
        # test_multiple_upload_field_accepts_heic
        override_settings(; WAGTAILIMAGES_EXTENSIONS = ["gif", "jpg", "jpeg", "png", "webp", "avif", "heic"]) do
            r = get(c, ia_url("images_add_multiple"))
            @test r.status == 200
            @test ia_attr(ia_select_one(ia_soup(r), "input[type='file'][multiple]"), "accept") == "image/*, image/heic, image/avif"
        end
        # test_multiple_upload_field_without_avif
        override_settings(; WAGTAILIMAGES_EXTENSIONS = ["gif", "jpg", "jpeg", "png", "webp"]) do
            r = get(c, ia_url("images_add_multiple"))
            @test r.status == 200 && ia_attr(ia_select_one(ia_soup(r), "input[type='file'][multiple]"), "accept") == "image/*"
        end
        # test_add_max_file_size_context_variables
        override_settings(; WAGTAILIMAGES_MAX_UPLOAD_SIZE = 1000) do
            r = get(c, ia_url("images_add_multiple"))
            @test r.context["max_filesize"] == 1000
            @test r.context["error_max_file_size"] == "This file is too big. Maximum filesize 1000 bytes."
        end
        # test_add_error_max_file_size_escaped, test_add_error_accepted_file_types_escaped: escapejs of the template's
        # values (render_to_string with a changed context) aren't ported
        # test_add_post
        r = ia_add_multiple(c, Dict("title" => "test title", "files[]" => ia_upload("test.png", ia_png_bytes())))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        @test IA_MULTI_EDIT_FORM in r.templates
        @test haskey(r.context, "image") && r.context["image"].title == "test title"
        @test r.context["image"].file_size > 0 && !isempty(r.context["image"].file_hash)
        uploaded = get(objects(Image); title = "test title")
        @test !occursin("title", JuangoCMS.image_filename(uploaded)) && occursin(".png", JuangoCMS.image_filename(uploaded))
        @test haskey(r.context, "form")
        @test r.context["edit_action"] == "/admin/images/multiple/$(r.context["image"].id)/"
        @test r.context["delete_action"] == "/admin/images/multiple/$(r.context["image"].id)/delete/"
        @test r.context["form"].initial[:title] == "test title"
        j = ia_json(r)
        @test all(k -> haskey(j, k), ["form", "image_id", "success", "duplicate"])
        @test j["image_id"] == r.context["image"].id && j["success"] === true && j["duplicate"] === false
        # test_add_post_no_title (its title is the file's name)
        r = ia_add_multiple(c, Dict("files[]" => ia_upload("no-title.png", ia_png_bytes(; colour = "red")));
                            headers = Dict("X-Requested-With" => "XMLHttpRequest"))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        @test haskey(r.context, "image") && r.context["image"].file_size > 0 && !isempty(r.context["image"].file_hash)
        uploaded = get(objects(Image); title = "no-title.png")
        @test JuangoCMS.image_filename(uploaded) == "no-title.png"
        @test haskey(r.context, "form") && r.context["form"].initial[:title] == "no-title.png"
        j = ia_json(r)
        @test haskey(j, "form") && haskey(j, "success")
        # test_add_post_nofile
        @test ia_add_multiple(c, Dict{String,Any}()).status == 400
        # test_add_post_badfile
        r = ia_add_multiple(c, Dict("files[]" => ia_upload("test.png", "This is not an image!")))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        j = ia_json(r)
        @test !haskey(j, "image_id") && !haskey(j, "form") && j["success"] === false
        @test j["error_message"] == "Upload a valid image. The file you uploaded was either not an image or a corrupted image."
        # test_add_post_bad_extension
        override_settings(; WAGTAILIMAGES_EXTENSIONS = ["jpg", "gif"]) do
            for name in ["test.txt", "test.png"]
                r = ia_add_multiple(c, Dict("files[]" => ia_upload(name, ia_png_bytes())))
                @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
                j = ia_json(r)
                @test !haskey(j, "image_id") && !haskey(j, "form") && j["success"] === false
                @test (name, j["error_message"]) == (name, "Not a supported image format. Supported formats: JPG, GIF.")
            end
        end
        # test_edit_get
        @test get(c, ia_url("images_edit_multiple"; image_id = image.id)).status == 405
        # test_edit_post
        r = post(c, ia_url("images_edit_multiple"; image_id = image.id),
                 Dict("image-$(image.id)-title" => "New title!", "image-$(image.id)-tags" => "cromarty, finisterre"))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        j = ia_json(r)
        @test haskey(j, "image_id") && !haskey(j, "form") && j["image_id"] == image.id && j["success"] === true
        @test ia_reload(image).title == "New title!" && "cromarty" in Juango.tag_names(ia_reload(image))
        # test_edit_post_validation_error
        r = post(c, ia_url("images_edit_multiple"; image_id = image.id), Dict("image-$(image.id)-title" => "", "image-$(image.id)-tags" => ""))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json" && IA_MULTI_EDIT_FORM in r.templates
        @test ia_errors(r.context["form"], "title") == ["This field is required."]
        j = ia_json(r)
        @test haskey(j, "image_id") && haskey(j, "form") && j["image_id"] == image.id && j["success"] === false
        # test_delete_get
        @test get(c, ia_url("images_delete_multiple"; image_id = image.id)).status == 405
        # test_delete_post
        r = post(c, ia_url("images_delete_multiple"; image_id = image.id))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "application/json"
        @test !exists(filter(objects(Image); id = image.id))
        j = ia_json(r)
        @test j["image_id"] == image.id && j["success"] === true
    end
    ia_block() do
        # test_add_post_duplicate
        c, _ = ia_login()
        post_image(title = "test title") = ia_add_multiple(c, Dict("title" => title, "files[]" => ia_upload("test.png", ia_png_bytes())))
        post_image()
        r = post_image("test title duplicate")
        @test r.status == 200 && "cms/admin/images/confirm_duplicate_upload.html" in r.templates
        @test r.context["image"].title == "test title duplicate"
        j = ia_json(r)
        @test haskey(j, "form") && haskey(j, "confirm_duplicate_upload") && j["success"] === true && j["duplicate"] === true
    end
    ia_block() do
        # test_add_post_duplicate_choose_permission (a duplicate of an image the user may not choose isn't one)
        c, user = ia_login()
        bakers = ia_group("Bakers"; perms = ["access_admin"])
        bakery = ia_collection("Bakery")
        grant_collection_permission!(bakers, bakery, "add_image")
        post_image(title = "test title") = ia_add_multiple(c, Dict("title" => title, "files[]" => ia_upload("test.png", ia_png_bytes()),
                                                                   "collection" => bakery.id))
        post_image()
        user.is_superuser = false
        Juango.add!(user.groups, bakers)
        save!(user)
        r = post_image("test title duplicate")
        @test r.status == 200 && !("cms/admin/images/confirm_duplicate_upload.html" in r.templates)
        @test r.context["image"].title == "test title duplicate"
        j = ia_json(r)
        @test j["success"] === true && j["duplicate"] === false && haskey(j, "form") && !haskey(j, "confirm_duplicate_upload")
    end
end

# TestMultipleImageUploaderWithCustomImageModel: no custom image models
# TestMultipleImageUploaderWithCustomRequiredFields: no custom image models, nor the UploadedFile / create_from_uploaded_image flow

# --- TestURLGeneratorView --------------------------------------------------------------------------------------------

@testset "wagtail test_admin_views: TestURLGeneratorView" begin
    ia_block() do
        image = ia_image()
        c, user = ia_login()
        gen_url = ia_url("images_url_generator"; image_id = image.id)
        # test_get
        r = get(c, gen_url)
        @test r.status == 200 && "cms/admin/images/url_generator.html" in r.templates
        @test "cms/admin/images/url_generator_output.html" in r.templates && "cms/admin/base.html" in r.templates
        form = r.context["form"]
        @test form.initial[:width] == image.width && form.initial[:height] == image.height
        @test form.initial[:filter_method] == "original" && form.initial[:closeness] == "0"
        soup = ia_soup(r)
        f = ia_select_one(soup, "form#image-url-generator-form")
        @test f !== nothing && occursin("w-swap", ia_attr(f, "data-controller"))
        @test ia_attr(f, "data-w-swap-loading-class") == "loading"
        @test ia_attr(f, "data-w-swap-messages-value") == "{\"400\": \"The filter options you have selected are not valid.\"}"
        @test ia_attr(f, "data-w-swap-src-value") == ia_url("images_url_generator_output"; image_id = image.id)
        @test ia_attr(f, "data-w-swap-target-value") == "output[form='image-url-generator-form']"
        @test endswith(r.context["preview_url"], "/images/$(image.id)/preview/original/")
        @test endswith(r.context["result_url"], "/$(image.id)/original/")
        # (the breadcrumbs aren't ported)
        closeness = ia_select_one(ia_select_one(soup, "main form"), "input[name=closeness]")
        @test closeness !== nothing && ia_attr(closeness, "min") == "0" && ia_attr(closeness, "max") == "100"
        # test_get_with_search_params (-c5 isn't part of a max filter)
        r = get(c, gen_url * "?filter_method=max&closeness=5")
        @test r.status == 200
        form = r.context["form"]
        @test form.initial[:width] == image.width && form.initial[:height] == image.height
        @test form.initial[:filter_method] == "max" && form.initial[:closeness] == "5"
        @test endswith(r.context["preview_url"], "/images/$(image.id)/preview/max-640x480/")
        @test endswith(r.context["result_url"], "/$(image.id)/max-640x480/")
        # test_get_with_all_search_params
        r = get(c, gen_url * "?filter_method=fill&width=75&height=50&closeness=5")
        @test r.status == 200
        form = r.context["form"]
        @test form.initial[:width] == "75" && form.initial[:height] == "50"
        @test form.initial[:filter_method] == "fill" && form.initial[:closeness] == "5"
        @test endswith(r.context["preview_url"], "/images/$(image.id)/preview/fill-75x50-c5/")
        @test endswith(r.context["result_url"], "/$(image.id)/fill-75x50-c5/")
        # test_get_with_bad_search_params
        r = get(c, gen_url * "?filter_method=bad&width=75&height=50&closeness=5")
        @test r.status == 200
        messages = cms_messages(c, r)
        @test length(messages) == 1 && occursin("The filter options you have selected are not valid.", messages[1])
        # test_get_bad_permissions
        ia_demote!(user)
        @test ia_redirects(get(c, gen_url), ia_url("home"))
    end
end

@testset "wagtail test_admin_views: TestURLGeneratorViewOutput" begin
    ia_block() do
        image = ia_image()
        c, user = ia_login()
        out_url(q = "") = ia_url("images_url_generator_output"; image_id = image.id) * q
        # (the result URL and the preview's src of an output response)
        result_of(r) = (soup = ia_soup(r); (ia_text(ia_select_one(soup, "textarea#result-url")), ia_attr(ia_select_one(soup, "img"), "src")))
        preview(spec) = ia_url("images_preview"; image_id = image.id, filter_spec = spec)
        # test_get (only the output's template)
        r = get(c, out_url("?filter_method=fill&width=800&height=600"))
        @test r.status == 200
        @test !("cms/admin/images/url_generator.html" in r.templates) && "cms/admin/images/url_generator_output.html" in r.templates
        @test !("cms/admin/base.html" in r.templates)
        @test result_of(r) == (ia_serve_url(image, "fill-800x600"), preview("fill-800x600"))
        # test_get_bad_image
        @test get(c, ia_url("images_url_generator_output"; image_id = image.id + 1) * "?filter_method=fill&width=800&height=600").status == 404
        # test_get_bad_filter_spec
        r = get(c, out_url("?filter_method=<img src=x onerror=alert(1)>"))
        @test r.status == 400 && Juango.getheader(r, "Content-Type") == "text/plain"
        @test text(r) == "Invalid filter spec: `<img src=x onerror=alert(1)>`. Unrecognised operation: <img src=x onerror=alert(1)>."
        # test_get_with_default_filter_spec
        r = get(c, out_url())
        @test r.status == 200 && result_of(r) == (ia_serve_url(image, "original"), preview("original"))
        # test_get_with_width_filter_spec (the height isn't part of a width filter)
        r = get(c, out_url("?filter_method=width&width=800&height=300"))
        @test r.status == 200 && result_of(r) == (ia_serve_url(image, "width-800"), preview("width-800"))
        # test_get_with_height_filter_spec (nor the width and closeness of a height filter)
        r = get(c, out_url("?filter_method=height&width=800&height=320&closeness=20"))
        @test r.status == 200 && result_of(r) == (ia_serve_url(image, "height-320"), preview("height-320"))
        # test_get_with_fill_with_defaults_filter_spec, test_get_with_min_with_defaults_filter_spec,
        # test_get_with_max_with_defaults_filter_spec (the image's own size)
        for m in ["fill", "min", "max"]
            r = get(c, out_url("?filter_method=$m"))
            @test r.status == 200 && result_of(r) == (ia_serve_url(image, "$m-640x480"), preview("$m-640x480"))
        end
        # test_get_with_fill_with_all_values_filter_spec
        r = get(c, out_url("?filter_method=fill&width=320&height=120&closeness=20"))
        @test r.status == 200 && result_of(r) == (ia_serve_url(image, "fill-320x120-c20"), preview("fill-320x120-c20"))
        # test_get_no_collection_permissions (the model-level permission alone: not allowed to see the generator)
        ia_demote!(user, ("access_admin", "change_image"))
        r = get(c, out_url("?filter_method=fill&width=800&height=600"))
        @test ia_redirects(r, ia_url("home"))
    end
    ia_block() do
        # test_get_bad_permissions (a permission at another collection: told so about this image)
        image = ia_image()
        c, user = ia_login()
        ia_demote!(user)
        changers = ia_group("Image changers")
        grant_collection_permission!(changers, ia_collection("New collection"), "change_image")
        Juango.add!(user.groups, changers)
        r = get(c, ia_url("images_url_generator_output"; image_id = image.id) * "?filter_method=fill&width=800&height=600")
        @test r.status == 403 && text(r) == "You do not have permission to generate a URL for this image."
    end
end

# --- TestPreviewView -------------------------------------------------------------------------------------------------

@testset "wagtail test_admin_views: TestPreviewView" begin
    ia_block() do
        image = ia_image()
        superuser = ia_user("superuser"; superuser = true)
        limited_group = ia_group("Limited users"; perms = ["access_admin"])
        limited_collection = ia_collection("Limited")
        grant_collection_permission!(limited_group, limited_collection, "change_image")
        limited_user = ia_user("limited"; groups = [limited_group])
        c = ia_client(superuser)
        preview(spec) = ia_url("images_preview"; image_id = image.id, filter_spec = spec)
        # test_get
        r = get(c, preview("fill-800x600"))
        @test r.status == 200 && Juango.getheader(r, "Content-Type") == "image/png"
        # test_preview_with_optimizer: no Willow optimizers
        # test_get_invalid_filter_spec
        @test get(c, preview("bad-filter-spec")).status == 400
        # test_get_allowed_filter_specs (the URL generator's filters only)
        for (spec, code) in [("original", 200), ("width-100", 200), ("height-100", 200), ("min-100x100", 200), ("max-100x100", 200),
                             ("fill-100x100", 200), ("scale-200", 400)]
            @test (spec, get(c, preview(spec)).status) == (spec, code)
        end
        # test_get_limited_permissions
        c = ia_client(limited_user)
        r = get(c, preview("original"))
        @test r.status == 302 && ia_denied(c, r)
        image.collection_id = limited_collection.id
        save!(image)
        @test get(c, preview("original")).status == 200
    end
end

# --- TestEditOnlyPermissions -----------------------------------------------------------------------------------------

@testset "wagtail test_admin_views: TestEditOnlyPermissions" begin
    ia_block() do
        image = ia_image(; title = "Test image")
        changers = ia_group("Image changers"; perms = ["access_admin"])
        grant_collection_permission!(changers, ia_root_collection(), "change_image")
        c = ia_client(ia_user("changeonly"; groups = [changers]))
        # test_get_index (no "Add an image" button; others' images are shown)
        r = get(c, ia_url("images_index"))
        @test r.status == 200 && "cms/admin/images/index.html" in r.templates
        @test !occursin("Add an image", text(r)) && occursin("Test image", text(r))
        # test_search
        r = get(c, ia_url("images_index"); data = Dict("q" => "Hello"))
        @test r.status == 200 && r.context["query_string"] == "Hello"
        # test_get_add
        @test ia_redirects(get(c, ia_url("images_add")), ia_url("home"))
        # test_get_edit
        r = get(c, ia_url("images_edit"; image_id = image.id))
        @test r.status == 200 && "cms/admin/images/edit.html" in r.templates
        # test_get_delete
        r = get(c, ia_url("images_delete"; image_id = image.id))
        @test r.status == 200 && "cms/admin/images/confirm_delete.html" in r.templates
        # test_get_add_multiple
        @test ia_redirects(get(c, ia_url("images_add_multiple")), ia_url("home"))
    end
end

@testset "wagtail test_admin_views: TestImageAddMultipleView" begin
    ia_block() do
        # test_as_superuser
        c, _ = ia_login()
        r = get(c, ia_url("images_add_multiple"))
        @test r.status == 200 && "cms/admin/images/multiple/add.html" in r.templates
        # test_as_ordinary_editor
        adders = ia_group("Image adders"; perms = ["access_admin"])
        grant_collection_permission!(adders, ia_root_collection(), "add_image")
        c = ia_client(ia_user("editor"; groups = [adders]))
        r = get(c, ia_url("images_add_multiple"))
        @test r.status == 200 && "cms/admin/images/multiple/add.html" in r.templates
    end
end
