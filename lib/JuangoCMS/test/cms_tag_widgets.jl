# The editor's tag field and tags loaded together (#452): Wagtail's AdminTagWidget, TagField and tag autocomplete view
# (wagtail/admin/tests/test_widgets.py TestAdminTagWidget and TestTagField, admin/tests/tests.py TestTagsAutocomplete, and
# the tag tests of images' and documents' test_form_overrides.py), django-modelcluster's tests/tests/test_tag.py
# test_prefetch_tags_actually_prefetches, and a TaggableManager's default TagField (taggit's `TaggableManager.formfield`):
# under `fields = "__all__"`, in an InlinePanel without panels of its own and in a snippet's default form. Models are named
# Tw, helpers tw_.
# julia --project=test lib/JuangoCMS/test/cms_tag_widgets.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module TwTests
using Juango, JuangoCMS
"Wagtail's RestaurantTag: a tag model of its own, whose tags aren't free (`free_tagging = False`)."
@model struct TwRestaurantTag
    name = CharField(max_length = 100, unique = true)
    slug = SlugField(max_length = 100, unique = true)
    Meta(app_label = "cmstests", table = "cmstests_twrestauranttag", verbose_name = "tag", verbose_name_plural = "tags")
end
JuangoCMS.is_tag_model(::Type{TwRestaurantTag}) = true
JuangoCMS.free_tagging(::Type{TwRestaurantTag}) = false
"modelcluster's Place: a ClusterTaggableManager."
@model struct TwPlace
    name = CharField(max_length = 255)
    tags = ClusterTaggableManager(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_twplace")
end
"A plain TaggableManager (taggit's)."
@model struct TwPost
    title = CharField(max_length = 255)
    tags = TaggableManager()
    Meta(app_label = "cmstests", table = "cmstests_twpost")
end
"A page whose InlinePanel's child model has no panels of its own (its editable fields, its tags among them)."
@model struct TwPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_twpage")
end
@model struct TwPageItem <: Orderable
    page = ParentalKey(TwPage; related_name = :items, on_delete = :CASCADE)
    caption = CharField(max_length = 255)
    tags = ClusterTaggableManager(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_twpageitem")
end
JuangoCMS.content_panels(::Type{TwPage}) = Panel[TitleFieldPanel(:title), InlinePanel(:items)]
"A snippet without panels: its default form has its tags."
@model struct TwSnippet
    text = CharField(max_length = 255)
    tags = ClusterTaggableManager(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_twsnippet")
end
end # module TwTests
const TW = TwTests

redirect_stdout(devnull) do
    ms = Any[TW.TwRestaurantTag, TW.TwPlace, TW.TwPost, TW.TwPage, TW.TwPageItem, TW.TwSnippet]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); push!(CMS_EXTRA_TYPES, TW.TwPage)
end
register_snippet(TW.TwSnippet)
Juango.update_permissions!(Any[TW.TwSnippet])

tw_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
"An attribute's value in the first tag of the HTML that has it (unescaped), or nothing."
function tw_attr(html, name)
    m = match(Regex("(?:^|[\\s<])" * name * "=\"([^\"]*)\""), html)
    m === nothing ? nothing : Juango.html_unescape(m.captures[1])
end
"What a tag input gives Wagtail's tag script (Wagtail's `get_js_init_params`): its id, the autocomplete URL, the options."
tw_js_init_params(html) = Any[tw_attr(html, "id"), tw_attr(html, "data-w-tag-url-value"), Juango.JSON.parse(tw_attr(html, "data-w-tag-options-value"))]
tw_options(; allowSpaces = true, tagLimit = nothing, autocompleteOnly = false) =
    Dict{String,Any}("allowSpaces" => allowSpaces, "tagLimit" => tagLimit, "autocompleteOnly" => autocompleteOnly)
tw_form(field, data = nothing) = Juango.Form([:tags => field]; data = data)
tw_json(r) = Juango.JSON.parse(text(r))
tw_tag_count(@nospecialize(obj)) = count(filter(TaggitItem; content_type = get_for_model(typeof(obj)), object_id = obj.pk))
const TW_COMMENTS = Dict{String,Any}("comments-TOTAL_FORMS" => "0", "comments-INITIAL_FORMS" => "0", "comments-MIN_NUM_FORMS" => "0",
                                     "comments-MAX_NUM_FORMS" => "1000")

# --- wagtail/admin/tests/test_widgets.py ------------------------------------------------------------------------------

@testset "wagtail test_widgets: TestAdminTagWidget" begin
    cms_block() do
        url = tw_url("tag_autocomplete")
        @test endswith(url, "/tag-autocomplete/")
        # test_render_js_init_basic
        html = string(Juango.render(AdminTagWidget(), "tags", nothing; attrs = Dict("id" => "alpha")))
        @test tw_attr(html, "data-controller") == "w-tag" && tw_attr(html, "data-w-tag-delay-value") == "200"
        @test tw_js_init_params(html) == Any["alpha", url, tw_options()]
        @test occursin("<input type=\"text\" name=\"tags\"", html)
        # test_render_js_init_no_spaces_allowed
        override_settings(; WAGTAIL_TAG_SPACES_ALLOWED = false) do
            html = string(Juango.render(AdminTagWidget(), "tags", nothing; attrs = Dict("id" => "alpha")))
            @test tw_js_init_params(html) == Any["alpha", url, tw_options(; allowSpaces = false)]
        end
        # test_render_js_init_with_tag_limit
        override_settings(; WAGTAIL_TAG_LIMIT = 5) do
            html = string(Juango.render(AdminTagWidget(), "tags", nothing; attrs = Dict("id" => "alpha")))
            @test tw_js_init_params(html) == Any["alpha", url, tw_options(; tagLimit = 5)]
        end
        # test_render_js_init_with_tag_model (the model's autocomplete URL; its free_tagging = false: autocomplete only)
        model_url = tw_url("tag_model_autocomplete"; app_label = "cmstests", model_name = "twrestauranttag")
        @test endswith(model_url, "/tag-autocomplete/cmstests/twrestauranttag/")
        html = string(Juango.render(AdminTagWidget(; tag_model = TW.TwRestaurantTag), "tags", nothing; attrs = Dict("id" => "alpha")))
        @test tw_js_init_params(html) == Any["alpha", model_url, tw_options(; autocompleteOnly = true)]
        # test_render_with_free_tagging_false
        html = string(Juango.render(AdminTagWidget(; free_tagging = false), "tags", nothing; attrs = Dict("id" => "alpha")))
        @test tw_js_init_params(html) == Any["alpha", url, tw_options(; autocompleteOnly = true)]
        # test_render_with_free_tagging_true
        html = string(Juango.render(AdminTagWidget(; tag_model = TW.TwRestaurantTag, free_tagging = true), "tags", nothing; attrs = Dict("id" => "alpha")))
        @test tw_js_init_params(html) == Any["alpha", model_url, tw_options()]
        # test_tags_help_text_spaces_allowed
        override_settings(; WAGTAIL_TAG_SPACES_ALLOWED = true) do
            w = AdminTagWidget()
            help_text = Juango.get_context(w, "tags", nothing, Dict{String,Any}())["widget"]["help_text"]
            @test help_text == "Multi-word tags with spaces will automatically be enclosed in double quotes (\")."
            @test occursin("<p class=\"help\">" * Juango.escape_html(help_text) * "</p>", string(Juango.render(w, "tags", nothing)))
        end
        # test_tags_help_text_no_spaces_allowed
        override_settings(; WAGTAIL_TAG_SPACES_ALLOWED = false) do
            w = AdminTagWidget()
            help_text = Juango.get_context(w, "tags", nothing, Dict{String,Any}())["widget"]["help_text"]
            @test help_text == "Tags can only consist of a single word, no spaces allowed."
            @test occursin("<p class=\"help\">" * Juango.escape_html(help_text) * "</p>", string(Juango.render(w, "tags", nothing)))
        end
        # (its value: the tags as taggit's TagWidget writes them; a string as it is)
        @test tw_attr(string(Juango.render(AdminTagWidget(), "tags", ["wagtail", "bird watching"])), "value") == "\"bird watching\", wagtail"
        @test tw_attr(string(Juango.render(AdminTagWidget(), "tags", "a, b")), "value") == "a, b"
        @test tw_attr(string(Juango.render(AdminTagWidget(), "tags", nothing)), "value") === nothing
    end
end

@testset "wagtail test_widgets: TestTagField" begin
    cms_block() do
        create(TW.TwRestaurantTag; name = "Italian", slug = "italian")
        create(TW.TwRestaurantTag; name = "Indian", slug = "indian")
        # test_tag_whitelisting (RestaurantTag's free_tagging = false: only the tags that exist)
        form = tw_form(AdminTagField(; tag_model = TW.TwRestaurantTag), Dict("tags" => "Italian, delicious"))
        @test is_valid(form)
        @test form.cleaned_data[:tags] == ["Italian"]
        # test_override_free_tagging
        form = tw_form(AdminTagField(; tag_model = TW.TwRestaurantTag, free_tagging = true), Dict("tags" => "Italian, delicious"))
        @test is_valid(form)
        @test Set(form.cleaned_data[:tags]) == Set(["Italian", "delicious"])
        # test_tag_over_one_hundred_characters
        form = tw_form(AdminTagField(; tag_model = TW.TwRestaurantTag), Dict("tags" => "a"^101))
        @test !is_valid(form)
        @test form.errors[:tags] == ["Tag(s) $("a"^101) are over 100 characters."]
        # (the default tag model, taggit's: free tags; its widget the editor's)
        f = AdminTagField()
        @test f.widget isa AdminTagWidget && f.widget.tag_model === TaggitTag
        form = tw_form(AdminTagField(), Dict("tags" => "brand new, \"two words\""))
        @test is_valid(form) && form.cleaned_data[:tags] == ["brand new", "two words"]
    end
end

# --- the tag forms of images and documents (wagtail/images/tests/test_form_overrides.py, documents' too) --------------------

@testset "wagtail test_form_overrides: the tags of the image and document forms" begin
    cms_block() do
        for (name, form) in (("image", JuangoCMS.image_form()), ("document", JuangoCMS.document_form()))
            # test_get_image_form_widgets / test_get_document_form_widgets (the tags)
            f = only(x for x in form.fields if x.name === :tags)
            @test f.widget isa AdminTagWidget
            @test f.widget.tag_model === TaggitTag
        end
        # (test_tags_longer_than_max_characters: cms_images.jl and cms_documents.jl)
    end
end

# --- wagtail/admin/tests/tests.py --------------------------------------------------------------------------------------------

@testset "wagtail tests: TestTagsAutocomplete" begin
    cms_block() do
        c = Client()
        cms_login(c)
        create(TaggitTag; name = "Test", slug = "test")
        create(TW.TwRestaurantTag; name = "Italian", slug = "italian")
        create(TW.TwRestaurantTag; name = "Indian", slug = "indian")
        ac(term = nothing; url = tw_url("tag_autocomplete")) = get(c, url; data = term === nothing ? Dict{String,Any}() : Dict("term" => term))
        function json_of(r)
            @test r.status == 200
            @test Juango.getheader(r, "Content-Type") == "application/json"
            tw_json(r)
        end
        # test_tags_autocomplete
        @test json_of(ac("test")) == ["Test"]
        # test_tags_autocomplete_partial_match
        @test json_of(ac("te")) == ["Test"]
        # test_tags_autocomplete_different_term
        @test json_of(ac("hello")) == []
        # test_tags_autocomplete_no_term
        @test json_of(ac()) == []
        # test_tags_autocomplete_custom_model (and not the standard tag model's)
        model_url = tw_url("tag_model_autocomplete"; app_label = "cmstests", model_name = "twrestauranttag")
        @test json_of(ac("ital"; url = model_url)) == ["Italian"]
        @test json_of(ac("test"; url = model_url)) == []
        # (a model that isn't a tag model, or none: a 404)
        @test ac("x"; url = tw_url("tag_model_autocomplete"; app_label = "cmstests", model_name = "twplace")).status == 404
        @test ac("x"; url = tw_url("tag_model_autocomplete"; app_label = "cmstests", model_name = "nosuchmodel")).status == 404
        # test_tags_autocomplete_limit (10 at most, by name)
        tags = [create(TaggitTag; name = "Tag $i", slug = "tag-$i") for i in 0:14]
        data = json_of(ac("Tag"))
        @test length(data) == 10
        @test data == [t.name for t in sort(tags; by = t -> t.name)[1:10]]
        # (the editor's view: a login)
        r = get(Client(), tw_url("tag_autocomplete"); data = Dict("term" => "te"))
        @test r.status == 302
    end
end

# --- django-modelcluster's tests/tests/test_tag.py ----------------------------------------------------------------------------

@testset "modelcluster test_tag: test_prefetch_tags_actually_prefetches" begin
    cms_block() do
        mission_burrito = TW.TwPlace(; name = "Mission Burrito")
        add!(mission_burrito.tags, "mexican", "burrito")
        save!(mission_burrito)
        atomic_burger = TW.TwPlace(; name = "Atomic Burger")
        add!(atomic_burger.tags, "burger")
        save!(atomic_burger)
        names1 = names2 = nothing
        n = nq() do
            places = collect(prefetch_related(order_by(objects(TW.TwPlace), "name"), "tags"))
            @test places[1].name == "Atomic Burger"
            names1 = [tag.name for tag in places[1].tags]
            @test places[2].name == "Mission Burrito"
            names2 = [tag.name for tag in places[2].tags]
        end
        @test n == 2
        @test sort(names1) == ["burger"]
        @test sort(names2) == ["burrito", "mexican"]
        # (test_prefetching_and_then_adding_works_as_expected: the tags added after a prefetch are there)
        places = collect(prefetch_related(order_by(objects(TW.TwPlace), "name"), "tags"))
        add!(places[2].tags, "pizza")
        save!(places[2])
        @test sort([t.name for t in places[2].tags]) == ["burrito", "mexican", "pizza"]
        @test tw_tag_count(places[2]) == 3
        # (a plain TaggableManager too: tag_names reads the prefetched tags; changing them forgets them)
        a = create(TW.TwPost; title = "A"); add_tags!(a, "julia", "web")
        b = create(TW.TwPost; title = "B"); add_tags!(b, "cms")
        got = nothing
        @test nq(() -> (got = [tag_names(p) for p in prefetch_related(order_by(objects(TW.TwPost), "title"), :tags)])) == 2
        @test got == [["julia", "web"], ["cms"]]
        posts = collect(prefetch_related(order_by(objects(TW.TwPost), "title"), :tags))
        add_tags!(posts[2], "news")
        @test tag_names(posts[2]) == ["cms", "news"]
        remove_tags!(posts[1], "web")
        @test tag_names(posts[1]) == ["julia"]
        # (`tags__tag` after `tags`: the tags were loaded with their items, no query more)
        @test nq(() -> [[i.tag.name for i in p.tags] for p in prefetch_related(objects(TW.TwPost), :tags, "tags__tag")]) == 2
    end
end

# --- a TaggableManager's default TagField --------------------------------------------------------------------------------------

@testset "a TaggableManager's TagField under fields = \"__all__\"" begin
    cms_block() do
        # (a ClusterTaggableManager)
        PlaceForm = clusterform_factory(TW.TwPlace; fields = "__all__")
        form = PlaceForm()
        @test [f.name for f in form.form.fields] == [:name, :tags]
        tf = only(f for f in form.form.fields if f.name === :tags)
        @test tf.kind === :tags && tf.widget isa Juango.TagWidget          # (taggit's own, outside the editor)
        form = PlaceForm(Dict("name" => "Mission Burrito", "tags" => "burrito, fajita"); instance = TW.TwPlace())
        @test is_valid(form)
        place = save!(form)
        @test sort(tag_names(get(objects(TW.TwPlace); pk = place.pk))) == ["burrito", "fajita"]
        # (`exclude` leaves it out)
        @test !any(f -> f.name === :tags, clusterform_factory(TW.TwPlace; fields = "__all__", exclude = [:tags])().form.fields)
        # (a plain TaggableManager: required, as taggit's without blank = true)
        PostForm = clusterform_factory(TW.TwPost; fields = "__all__")
        @test any(f -> f.name === :tags, PostForm().form.fields)
        @test !is_valid(PostForm(Dict("title" => "Untagged", "tags" => ""); instance = TW.TwPost()))
        form = PostForm(Dict("title" => "Tagged", "tags" => "julia, web"); instance = TW.TwPost())
        @test is_valid(form)
        post = save!(form)
        @test tag_names(get(objects(TW.TwPost); pk = post.pk)) == ["julia", "web"]
        # (the editor's formfield_callback: the editor's tag field)
        EditorForm = clusterform_factory(TW.TwPlace; fields = "__all__", formfield_callback = JuangoCMS.cms_formfield)
        @test only(f for f in EditorForm().form.fields if f.name === :tags).widget isa AdminTagWidget
    end
end

@testset "a TaggableManager in a default InlinePanel and a snippet's default form" begin
    cms_block() do
        root = get(objects(Page); id = 2)
        c = Client()
        cms_login(c)
        # (the InlinePanel's child panels: the child's editable fields, its tags too)
        ip = InlinePanel(:items)
        cps = JuangoCMS.inline_child_panels(ip, JuangoCMS.inline_relation(TW.TwPage, ip))
        @test [p.field_name for p in JuangoCMS.field_panels(cps)] == [:caption, :tags]
        r = get(c, tw_url("add"; app = "cmstests", model = "twpage", parent_page_id = root.id))
        @test r.status == 200
        m = match(r"<input[^>]*name=\"items-__prefix__-tags\"[^>]*>", text(r))
        @test m !== nothing && tw_attr(m.match, "data-controller") == "w-tag" &&
              tw_attr(m.match, "data-w-tag-url-value") == tw_url("tag_autocomplete")
        data = merge(Dict{String,Any}("title" => "Tagged items", "slug" => "tagged-items", "action-publish" => "Publish",
                                      "items-TOTAL_FORMS" => "1", "items-INITIAL_FORMS" => "0", "items-MIN_NUM_FORMS" => "0",
                                      "items-MAX_NUM_FORMS" => "1000", "items-0-ORDER" => "1", "items-0-DELETE" => "",
                                      "items-0-caption" => "First", "items-0-tags" => "red, \"light blue\""), TW_COMMENTS)
        r = post(c, tw_url("add"; app = "cmstests", model = "twpage", parent_page_id = root.id), data)
        @test r.status == 302
        page = get(objects(TW.TwPage); slug = "tagged-items")
        item = only(collect(page.items))
        @test item.caption == "First" && tag_names(item) == ["light blue", "red"]
        # (a snippet without panels: its default form has its tags)
        @test :tags in [p.field_name for p in JuangoCMS.field_panels(JuangoCMS.model_edit_handler(TW.TwSnippet))]
        vs = JuangoCMS.snippet_viewset(TW.TwSnippet)
        r = get(c, JuangoCMS.viewset_url(vs, "add"))
        @test r.status == 200
        m = match(r"<input[^>]*name=\"tags\"[^>]*>", text(r))
        @test m !== nothing && tw_attr(m.match, "data-controller") == "w-tag"
        r = post(c, JuangoCMS.viewset_url(vs, "add"), Dict("text" => "Tagged snippet", "tags" => "alpha, beta"))
        @test r.status == 302
        s = get(objects(TW.TwSnippet); text = "Tagged snippet")
        @test tag_names(s) == ["alpha", "beta"]
    end
end
