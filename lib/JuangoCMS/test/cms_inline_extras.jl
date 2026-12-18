# InlinePanel and page form extras (#418): tags on child objects and pages (modelcluster's contrib.taggit,
# ClusterTaggableManager), an InlinePanel of a child model whose primary key isn't `id` (Wagtail's head_counts), custom
# page form classes (base_form_class: Wagtail's EventPageForm, ValidatedPageForm and FormClassAdditionalFieldPageForm)
# and the panel checks (wagtailadmin.W002 and E001). Ported: django-modelcluster's tests/tests/test_tag.py (TagTest),
# Wagtail's admin/tests/pages/test_create_page.py TestInlinePanelWithTags, test_edit_page.py's test_non_field_error and
# test_field_and_non_field_error, test_edit_handlers.py's TestPageEditHandlers form class tests and
# TestInlinePanelRelatedModelPanelConfigChecks, and snippets/tests/test_snippet_models.py's TestPanelConfigurationChecks.
# julia --project=test lib/JuangoCMS/test/cms_inline_extras.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsInlineExtrasTests
using Juango, JuangoCMS
# (modelcluster's Place and NonClusterPlace)
@model struct IpPlace
    name = CharField(max_length = 255)
    tags = ClusterTaggableManager(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_ipplace")
end
@model struct IpNonClusterPlace
    name = CharField(max_length = 255)
    tags = TaggableManager(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_ipnonclusterplace")
end
# (Wagtail's PersonPage and its addresses, with their tags)
@model struct IpPersonPage <: Page
    first_name = CharField(max_length = 255, verbose_name = "First Name")
    last_name = CharField(max_length = 255, verbose_name = "Last Name")
    Meta(app_label = "cmstests", table = "cmstests_ippersonpage")
end
@model struct IpAddress <: Orderable
    address = CharField(max_length = 255, verbose_name = "Address")
    tags = ClusterTaggableManager(blank = true)
    person = ParentalKey(IpPersonPage; related_name = :addresses, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_ipaddress", verbose_name = "address", verbose_name_plural = "addresses")
end
JuangoCMS.model_panels(::Type{IpAddress}) = Any[:address, :tags]
JuangoCMS.content_panels(::Type{IpPersonPage}) = Panel[TitleFieldPanel(:title), MultiFieldPanel([:first_name, :last_name]; heading = "Person"),
                                                       InlinePanel(:addresses)]
# (Wagtail's RestaurantPage: tags on the page itself)
@model struct IpRestaurantPage <: Page
    tags = ClusterTaggableManager(blank = true)
    Meta(app_label = "cmstests", table = "cmstests_iprestaurantpage")
end
JuangoCMS.content_panels(::Type{IpRestaurantPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:tags)]
# (Wagtail's EventPage head_counts: HeadCountRelatedModelUsingPK, a child model whose primary key is `custom_id`)
@model struct IpHeadCountPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_ipheadcountpage")
end
@model struct IpHeadCount
    custom_id = AutoField(primary_key = true)
    event_page = ParentalKey(IpHeadCountPage; on_delete = :CASCADE, related_name = :head_counts)
    head_count = IntegerField()
    Meta(app_label = "cmstests", table = "cmstests_ipheadcount")
end
JuangoCMS.model_panels(::Type{IpHeadCount}) = Any[:head_count]
JuangoCMS.content_panels(::Type{IpHeadCountPage}) = Panel[TitleFieldPanel(:title), InlinePanel(:head_counts; label = "head count")]
# (Wagtail's ValidatedPage and ValidatedPageForm: clean_foo)
@model struct IpValidatedPage <: Page
    foo = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_ipvalidatedpage")
end
JuangoCMS.content_panels(::Type{IpValidatedPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:foo)]
const IP_BAD_FORM_CLASS = Ref(false)          # (Wagtail's mock.patch.object(ValidatedPage, "base_form_class", BadFormClass))
# (ValidatedPageForm's clean_foo: "superbar" is allowed for a superuser, the form's `for_user`)
JuangoCMS.base_form_class(::Type{IpValidatedPage}) = IP_BAD_FORM_CLASS[] ? "BadFormClass" : AdminFormClass(; name = "ValidatedPageForm",
    clean_fields = Dict(:foo => function (form, v)
        u = form_for_user(form)
        (u !== nothing && u.is_superuser && v == "superbar") || v == "bar" || throw(ValidationError("Field foo must be bar"))
        v
    end))
# (Wagtail's FormClassAdditionalFieldPage: a panel of `code`, a field its form class adds)
@model struct IpFormClassAdditionalFieldPage <: Page
    location = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_ipformclassadditionalfieldpage")
end
JuangoCMS.content_panels(::Type{IpFormClassAdditionalFieldPage}) = Panel[TitleFieldPanel(:title), FieldPanel(:location), FieldPanel(:code)]
JuangoCMS.base_form_class(::Type{IpFormClassAdditionalFieldPage}) = AdminFormClass(; name = "FormClassAdditionalFieldPageForm",
    extra_fields = [:code => CharField(max_length = 5, help_text = "Enter SMS authentication code")],
    clean = form -> isempty(something(get(form.cleaned_data, :code, ""), "")) && throw(ValidationError("Code is not valid")))
# (TestInlinePanelRelatedModelPanelConfigChecks: EventPageSpeaker given tabbed panels, here models of their own)
@model struct IpCheckPage <: Page
    Meta(app_label = "cmstests", table = "cmstests_ipcheckpage")
end
@model struct IpCheckSettingsSpeaker
    page = ParentalKey(IpCheckPage; related_name = :settings_speakers, on_delete = :CASCADE)
    first_name = CharField(max_length = 255)
    last_name = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_ipchecksettingsspeaker")
end
@model struct IpCheckTwoTabSpeaker
    page = ParentalKey(IpCheckPage; related_name = :two_tab_speakers, on_delete = :CASCADE)
    first_name = CharField(max_length = 255)
    last_name = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_ipchecktwotabspeaker")
end
@model struct IpCheckHandlerSpeaker
    page = ParentalKey(IpCheckPage; related_name = :handler_speakers, on_delete = :CASCADE)
    first_name = CharField(max_length = 255)
    last_name = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_ipcheckhandlerspeaker")
end
JuangoCMS.settings_panels(::Type{IpCheckSettingsSpeaker}) = Panel[FieldPanel(:first_name), FieldPanel(:last_name)]
JuangoCMS.content_panels(::Type{IpCheckTwoTabSpeaker}) = Panel[FieldPanel(:first_name)]
JuangoCMS.promote_panels(::Type{IpCheckTwoTabSpeaker}) = Panel[FieldPanel(:last_name)]
JuangoCMS.content_panels(::Type{IpCheckHandlerSpeaker}) = Panel[FieldPanel(:first_name)]
JuangoCMS.edit_handler(::Type{IpCheckHandlerSpeaker}) = TabbedInterface([ObjectList([FieldPanel(:last_name)]; heading = "test")])
JuangoCMS.content_panels(::Type{IpCheckPage}) = Panel[TitleFieldPanel(:title), InlinePanel(:settings_speakers),
                                                      InlinePanel(:two_tab_speakers), InlinePanel(:handler_speakers)]
# (TestPanelConfigurationChecks: StandardSnippet given content_panels)
@model struct IpCheckSnippet
    text = CharField(max_length = 255)
    Meta(app_label = "cmstests", table = "cmstests_ipchecksnippet")
end
JuangoCMS.content_panels(::Type{IpCheckSnippet}) = Panel[FieldPanel(:text)]
end # module CmsInlineExtrasTests
const IPX = CmsInlineExtrasTests

redirect_stdout(devnull) do
    pages = Any[IPX.IpPersonPage, IPX.IpRestaurantPage, IPX.IpHeadCountPage, IPX.IpValidatedPage, IPX.IpFormClassAdditionalFieldPage,
                IPX.IpCheckPage]
    ms = Any[IPX.IpPlace, IPX.IpNonClusterPlace, pages..., IPX.IpAddress, IPX.IpHeadCount, IPX.IpCheckSettingsSpeaker,
             IPX.IpCheckTwoTabSpeaker, IPX.IpCheckHandlerSpeaker, IPX.IpCheckSnippet]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, pages)
end

"A page's latest revision."
ip_latest_rev(@nospecialize(p)) = get(objects(Revision); id = get(objects(Page); id = p.id).latest_revision_id)
ip_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
ip_login() = (c = Client(); cms_login(c); c)
ip_items(model) = filter(TaggitItem; content_type = get_for_model(model))
"The value of the first `<input name=...>` in the HTML, or nothing."
function ip_input_value(html, name)
    m = match(Regex("<input[^>]*name=\"" * name * "\"[^>]*>"), html)
    m === nothing && return nothing
    v = match(r"value=\"([^\"]*)\"", m.match)
    v === nothing ? "" : Juango.html_unescape(v.captures[1])
end
ip_tag_count(@nospecialize(obj)) = count(filter(TaggitItem; content_type = get_for_model(typeof(obj)), object_id = obj.pk))
"A formset's management form and rows (each with ORDER and DELETE when `order`), as POST data under `prefix`."
function ip_formset(prefix, rows; initial = 0, order = true)
    d = Dict{String,Any}("$prefix-TOTAL_FORMS" => string(length(rows)), "$prefix-INITIAL_FORMS" => string(initial),
                         "$prefix-MIN_NUM_FORMS" => "0", "$prefix-MAX_NUM_FORMS" => "1000")
    for (i, row) in enumerate(rows)
        order && (d["$prefix-$(i - 1)-ORDER"] = string(i))
        haskey(row, "DELETE") || (d["$prefix-$(i - 1)-DELETE"] = "")
        for (k, v) in row
            d["$prefix-$(i - 1)-$k"] = string(v)
        end
    end
    d
end
const IP_COMMENTS = Dict{String,Any}("comments-TOTAL_FORMS" => "0", "comments-INITIAL_FORMS" => "0", "comments-MIN_NUM_FORMS" => "0",
                                     "comments-MAX_NUM_FORMS" => "1000")

# --- modelcluster's tests/tests/test_tag.py ------------------------------------------------------------------------------

@testset "modelcluster test_tag: TagTest" begin
    cms_block() do
        @testset "test_can_access_tags_on_unsaved_instance" begin
            mission_burrito = IPX.IpPlace(; name = "Mission Burrito")
            @test count(mission_burrito.tags) == 0
            add!(mission_burrito.tags, "mexican", "burrito")
            @test count(mission_burrito.tags) == 2
            @test collect(mission_burrito.tags)[1] isa TaggitTag
            @test any(t -> t.name == "mexican", mission_burrito.tags)
            save!(mission_burrito)
            @test ip_tag_count(mission_burrito) == 2
            remove!(mission_burrito.tags, "burrito")
            @test count(mission_burrito.tags) == 1
            @test ip_tag_count(mission_burrito) == 2              # (not until it's saved)
            save!(mission_burrito)
            @test ip_tag_count(mission_burrito) == 1
            clear!(mission_burrito.tags)
            @test count(mission_burrito.tags) == 0
            @test ip_tag_count(mission_burrito) == 1
            save!(mission_burrito)
            @test ip_tag_count(mission_burrito) == 0
            set!(mission_burrito.tags, ["mexican", "burrito"])
            @test count(mission_burrito.tags) == 2
            @test ip_tag_count(mission_burrito) == 0
            save!(mission_burrito)
            @test ip_tag_count(mission_burrito) == 2
            # (read back: the saved tags, by name)
            again = get(objects(IPX.IpPlace); id = mission_burrito.id)
            @test !JuangoCMS.is_deferring(again.tags) && tag_names(again.tags) == ["burrito", "mexican"]
            @test collect(filter(objects(IPX.IpPlace); tags__tag__name = "mexican")) == [again]
        end
        @testset "test_prefetching_and_then_adding_works_as_expected" begin
            mission_burrito = IPX.IpPlace(; name = "Mission Burrito 2")
            add!(mission_burrito.tags, "mexican", "burrito")
            save!(mission_burrito)
            places = collect(prefetch_related(order_by(filter(objects(IPX.IpPlace); id = mission_burrito.id), "name"), :tags))
            @test sort([t.name for t in places[1].tags]) == ["burrito", "mexican"]
            add!(places[1].tags, "pizza")
            save!(places[1])
            @test sort([t.name for t in places[1].tags]) == ["burrito", "mexican", "pizza"]
            @test ip_tag_count(places[1]) == 3
        end
        @testset "assigned tags, update_fields and the constructor" begin
            p = IPX.IpPlace(; name = "Taqueria", tags = ["tacos", "salsa"])
            @test tag_names(p.tags) == ["salsa", "tacos"]
            save!(p)
            @test ip_tag_count(p) == 2
            p.tags = "tacos, \"hot sauce\""                      # (a string, as parse_tags reads it)
            save!(p; update_fields = [:name])                    # (the tags aren't named: kept in memory)
            @test ip_tag_count(p) == 2 && tag_names(p.tags) == ["hot sauce", "tacos"]
            save!(p; update_fields = [:tags])
            @test sort(tag_names(get(objects(IPX.IpPlace); id = p.id))) == ["hot sauce", "tacos"]
        end
        @testset "test_tag_form_field" begin
            PlaceForm = clusterform_factory(IPX.IpPlace; fields = [:name, :tags])
            mission_burrito = IPX.IpPlace(; name = "Mission Burrito 3")
            add!(mission_burrito.tags, "mexican", "burrito")
            form = PlaceForm(; instance = mission_burrito)
            @test length(form.form.initial[:tags]) == 2 && form.form.initial[:tags][1] isa TaggitTag
            form = PlaceForm(Dict("name" => "Mission Burrito 3", "tags" => "burrito, fajita"); instance = mission_burrito)
            @test is_valid(form)
            mission_burrito = save!(form; commit = false)
            names = [t.name for t in mission_burrito.tags]
            @test "burrito" in names && "fajita" in names && !("mexican" in names)
            @test get(objects(TaggitTag); name = "fajita") in mission_burrito.tags
        end
        @testset "test_create_with_tags" begin
            PlaceForm = clusterform_factory(IPX.IpPlace; fields = [:name, :tags])
            form = PlaceForm(Dict("name" => "Mission Burrito 4", "tags" => "burrito, fajita"); instance = IPX.IpPlace())
            @test is_valid(form)
            mission_burrito = save!(form)
            reloaded = get(objects(IPX.IpPlace); pk = mission_burrito.pk)
            @test Set(t.name for t in reloaded.tags) == Set(["burrito", "fajita"])
        end
        @testset "test_create_with_tags_with_plain_taggable_manager" begin
            PlaceForm = clusterform_factory(IPX.IpNonClusterPlace; fields = [:name, :tags])
            form = PlaceForm(Dict("name" => "Mission Burrito", "tags" => "burrito, fajita"); instance = IPX.IpNonClusterPlace())
            @test is_valid(form)
            mission_burrito = save!(form)
            reloaded = get(objects(IPX.IpNonClusterPlace); pk = mission_burrito.pk)
            @test Set(tag_names(reloaded)) == Set(["burrito", "fajita"])
        end
        @testset "test_render_tag_form" begin
            PlaceForm = clusterform_factory(IPX.IpPlace; fields = [:name, :tags])
            mission_burrito = IPX.IpPlace(; name = "Mission Burrito")
            add!(mission_burrito.tags, "burrito", "mexican")
            html = string(as_p(PlaceForm(; instance = mission_burrito)))
            m = match(r"<input[^>]*name=\"tags\"[^>]*>", html)
            @test m !== nothing && all(a -> occursin(a, m.match), ("type=\"text\"", "value=\"burrito, mexican\"", "id=\"id_tags\""))
        end
        @testset "test_case_insensitive_tags" begin
            override_settings(; TAGGIT_CASE_INSENSITIVE = true) do
                mission_burrito = IPX.IpPlace(; name = "Mission Burrito")
                add!(mission_burrito.tags, "burrito")
                add!(mission_burrito.tags, "Burrito")
                @test count(mission_burrito.tags) == 1
            end
        end
        @testset "test_integers" begin
            mission_burrito = IPX.IpPlace(; name = "Mission Burrito")
            @test_throws ArgumentError add!(mission_burrito.tags, 1)
            @test (try add!(mission_burrito.tags, 1); "" catch e; e.msg end) == "Cannot add 1 (Int64). Expected TaggitTag or a string."
        end
        @testset "serializable_data, from_serializable_data and copy_cluster" begin
            p = IPX.IpPlace(; name = "Data place")
            add!(p.tags, "one", "two")
            d = serializable_data(p)
            @test d["tags"] == ["one", "two"]
            q = from_serializable_data(IPX.IpPlace, d)
            @test JuangoCMS.is_deferring(q.tags) && tag_names(q.tags) == ["one", "two"]
            save!(q)
            @test ip_tag_count(q) == 2
            c, _ = copy_cluster(q)
            @test c.pk === nothing && tag_names(c.tags) == ["one", "two"]
            save!(c)
            @test ip_tag_count(c) == 2 && c.pk != q.pk
            @test JuangoCMS.from_cluster_json(IPX.IpPlace, to_cluster_json(q)).tags |> tag_names == ["one", "two"]
        end
    end
end
# (Wagtail's test_compare.py TestTagsFieldComparison, as Wagtail runs it: unsaved objects with a ClusterTaggableManager)
@testset "wagtail test_compare: TestTagsFieldComparison (unsaved objects)" begin
    cms_block() do
        tags = JuangoCMS.comparison_field(IPX.IpPlace, :tags)
        diff(c) = JuangoCMS.htmldiff(c).s
        a = IPX.IpPlace(; name = "a"); add!(a.tags, "wagtail", "bird")
        b = IPX.IpPlace(; name = "b"); add!(b.tags, "wagtail", "bird")
        c = JuangoCMS.TagsFieldComparison(tags, a, b)
        @test JuangoCMS.field_label(c) == "Tags" && diff(c) == "wagtail, bird" && !Juango.has_changed(c)
        b = IPX.IpPlace(; name = "b"); add!(b.tags, "wagtail", "motacilla")
        c = JuangoCMS.TagsFieldComparison(tags, a, b)
        @test diff(c) == """wagtail, <span class="deletion">bird</span>, <span class="addition">motacilla</span>""" && Juango.has_changed(c)
        @test JuangoCMS.comparison_class_for_field(tags) === JuangoCMS.TagsFieldComparison
    end
end
# (not ported: test_prefetch_tags_actually_prefetches: prefetch_related(:tags) fetches the tagged items, and their tags
# with a query each, so it takes more than two queries)

# --- Wagtail: tags on an InlinePanel's children and on a page ------------------------------------------------------------

@testset "wagtail test_create_page: TestInlinePanelWithTags" begin
    cms_block() do
        root_page = get(objects(Page); id = 2)
        c = ip_login()
        # test_create
        post_data = merge(Dict{String,Any}("title" => "Mr Benn", "slug" => "mr-benn", "first_name" => "William", "last_name" => "Benn",
                                           "action-publish" => "Publish"),
                          ip_formset("addresses", [Dict("address" => "52 Festive Road, London", "tags" => "shopkeeper, bowler-hat")]),
                          IP_COMMENTS)
        r = post(c, ip_url("add"; app = "cmstests", model = "ippersonpage", parent_page_id = root_page.id), post_data)
        @test assert_redirects(r, ip_url("explore"; parent_page_id = root_page.id))
        new_page = get(objects(IPX.IpPersonPage); slug = "mr-benn")
        @test count(first(new_page.addresses).tags) == 2
        address = first(new_page.addresses)
        @test sort(tag_names(address)) == ["bowler-hat", "shopkeeper"]
        # the edit form shows the child's tags
        r = get(c, ip_url("edit"; page_id = new_page.id))
        @test r.status == 200
        @test ip_input_value(text(r), "addresses-0-tags") == "bowler-hat, shopkeeper"
        # a draft changing them: in the revision only, until it's published
        post_data = merge(Dict{String,Any}("title" => "Mr Benn", "slug" => "mr-benn", "first_name" => "William", "last_name" => "Benn"),
                          ip_formset("addresses", [Dict("id" => address.id, "address" => "52 Festive Road, London", "tags" => "magician")]; initial = 1),
                          IP_COMMENTS)
        r = post(c, ip_url("edit"; page_id = new_page.id), post_data)
        @test assert_redirects(r, ip_url("edit"; page_id = new_page.id))
        @test sort(tag_names(get(objects(IPX.IpAddress); id = address.id))) == ["bowler-hat", "shopkeeper"]
        page = get(objects(IPX.IpPersonPage); id = new_page.id)
        rev = ip_latest_rev(page)
        @test rev.content["addresses"][1]["tags"] == ["magician"]
        draft = latest_revision_as_object(page)
        @test tag_names(first(draft.addresses).tags) == ["magician"]
        r = get(c, ip_url("edit"; page_id = new_page.id))
        @test ip_input_value(text(r), "addresses-0-tags") == "magician"
        publish!(rev)
        @test tag_names(get(objects(IPX.IpAddress); id = address.id)) == ["magician"]
    end
end

@testset "tags on a page (Wagtail's RestaurantPage): in its form, its revisions and its copies" begin
    cms_block() do
        root_page = get(objects(Page); id = 2)
        c = ip_login()
        post_data = merge(Dict{String,Any}("title" => "Dosa Place", "slug" => "dosa-place", "tags" => "indian, vegetarian"), IP_COMMENTS)
        r = post(c, ip_url("add"; app = "cmstests", model = "iprestaurantpage", parent_page_id = root_page.id), post_data)
        page = get(objects(IPX.IpRestaurantPage); slug = "dosa-place")
        @test assert_redirects(r, ip_url("edit"; page_id = page.id))
        @test tag_names(page) == ["indian", "vegetarian"]                     # (a new page's draft: its row has its tags)
        @test ip_latest_rev(page).content["tags"] == ["indian", "vegetarian"]
        r = get(c, ip_url("edit"; page_id = page.id))
        @test ip_input_value(text(r), "tags") == "indian, vegetarian"
        # (a page that isn't live takes a draft's changes, its tags too)
        r = post(c, ip_url("edit"; page_id = page.id), merge(Dict{String,Any}("title" => "Dosa Place", "slug" => "dosa-place",
                                                                              "tags" => "indian, vegetarian, dosa"), IP_COMMENTS))
        @test r.status == 302 && tag_names(page) == ["dosa", "indian", "vegetarian"]
        r = post(c, ip_url("edit"; page_id = page.id), merge(Dict{String,Any}("title" => "Dosa Place", "slug" => "dosa-place",
                                                                              "tags" => "indian, vegetarian", "action-publish" => "Publish"), IP_COMMENTS))
        @test r.status == 302 && tag_names(page) == ["indian", "vegetarian"]
        # a live page's draft: the revision has the new tags, the page keeps its own
        post_data = merge(Dict{String,Any}("title" => "Dosa Place", "slug" => "dosa-place", "tags" => "indian, \"south indian\""), IP_COMMENTS)
        r = post(c, ip_url("edit"; page_id = page.id), post_data)
        @test assert_redirects(r, ip_url("edit"; page_id = page.id))
        page = get(objects(IPX.IpRestaurantPage); id = page.id)
        @test tag_names(page) == ["indian", "vegetarian"]
        @test tag_names(latest_revision_as_object(page).tags) == ["indian", "south indian"]
        rev_a, rev_b = collect(order_by(page_revisions(page), "created_at", "id"))[end-1:end]
        publish!(ip_latest_rev(page))
        @test tag_names(get(objects(IPX.IpRestaurantPage); id = page.id)) == ["indian", "south indian"]
        # comparing the revisions: the tags (TagsFieldComparison: by slug)
        r = get(c, ip_url("revisions_compare"; page_id = page.id, revision_id_a = string(rev_a.id), revision_id_b = string(rev_b.id)))
        @test r.status == 200
        @test occursin("<span class=\"deletion\">vegetarian</span>", text(r)) && occursin("<span class=\"addition\">south-indian</span>", text(r))
        # a copy has the tags
        page = get(objects(IPX.IpRestaurantPage); id = page.id)
        copy_ = copy_page!(page; update_attrs = Dict(:slug => "dosa-place-2", :title => "Dosa Place 2"))
        @test tag_names(specific(copy_)) == ["indian", "south indian"]
        # (the API's tags field: those in memory)
        @test JuangoCMS.api_to_representation(JuangoCMS.TagsField(Juango.find_generic(Juango.generic_relations(IPX.IpRestaurantPage), :tags)),
                                              latest_revision_as_object(page), nothing) == ["indian", "south indian"]
    end
end

# --- Wagtail's head_counts: an InlinePanel of a child model whose primary key is `custom_id` -----------------------------

@testset "InlinePanel of a child model with its own primary key (Wagtail's head_counts)" begin
    cms_block() do
        root_page = get(objects(Page); id = 2)
        c = ip_login()
        add_url = ip_url("add"; app = "cmstests", model = "ipheadcountpage", parent_page_id = root_page.id)
        r = get(c, add_url)
        @test r.status == 200
        @test occursin("name=\"head_counts-TOTAL_FORMS\"", text(r)) && occursin("Add head count", text(r))
        post_data = merge(Dict{String,Any}("title" => "Semi Finals", "slug" => "semi-finals", "action-publish" => "Publish"),
                          ip_formset("head_counts", [Dict("head_count" => "22"), Dict("head_count" => "25")]; order = false), IP_COMMENTS)
        r = post(c, add_url, post_data)
        @test assert_redirects(r, ip_url("explore"; parent_page_id = root_page.id))
        page = get(objects(IPX.IpHeadCountPage); slug = "semi-finals")
        hcs = collect(order_by(page.head_counts, "custom_id"))
        @test [h.head_count for h in hcs] == [22, 25] && all(h -> h.custom_id isa Integer && h.pk == h.custom_id, hcs)
        # (a child read back from its data, as a revision's: it stands for its row)
        restored = JuangoCMS.from_serializable_data(IPX.IpHeadCount, JuangoCMS.serializable_data(hcs[1]))
        @test restored == hcs[1] && hash(restored) == hash(hcs[1]) && restored.pk == hcs[1].custom_id
        # the edit form: each child with its key in its hidden id
        r = get(c, ip_url("edit"; page_id = page.id))
        @test ip_input_value(text(r), "head_counts-0-id") == string(hcs[1].custom_id)
        @test ip_input_value(text(r), "head_counts-1-id") == string(hcs[2].custom_id)
        # edited: the first changed (found by its custom_id), the second deleted, a third added
        post_data = merge(Dict{String,Any}("title" => "Semi Finals", "slug" => "semi-finals", "action-publish" => "Publish"),
                          ip_formset("head_counts", [Dict("custom_id" => hcs[1].custom_id, "id" => hcs[1].custom_id, "head_count" => "23"),
                                                     Dict("id" => hcs[2].custom_id, "head_count" => "25", "DELETE" => "1"),
                                                     Dict("head_count" => "30")]; initial = 2, order = false), IP_COMMENTS)
        r = post(c, ip_url("edit"; page_id = page.id), post_data)
        @test r.status == 302
        hcs2 = collect(order_by(get(objects(IPX.IpHeadCountPage); id = page.id).head_counts, "custom_id"))
        @test [h.head_count for h in hcs2] == [23, 30]
        @test hcs2[1].custom_id == hcs[1].custom_id && !exists(filter(objects(IPX.IpHeadCount); custom_id = hcs[2].custom_id))
        # a draft: the revision keeps the children by their keys, and publishing it updates them in place
        post_data = merge(Dict{String,Any}("title" => "Semi Finals", "slug" => "semi-finals"),
                          ip_formset("head_counts", [Dict("id" => hcs2[1].custom_id, "head_count" => "24"),
                                                     Dict("id" => hcs2[2].custom_id, "head_count" => "30")]; initial = 2, order = false), IP_COMMENTS)
        r = post(c, ip_url("edit"; page_id = page.id), post_data)
        @test r.status == 302
        page = get(objects(IPX.IpHeadCountPage); id = page.id)
        rev = ip_latest_rev(page)
        @test [d["pk"] for d in rev.content["head_counts"]] == [hcs2[1].custom_id, hcs2[2].custom_id]
        @test [d["head_count"] for d in rev.content["head_counts"]] == [24, 30]
        @test [h.head_count for h in order_by(page.head_counts, "custom_id")] == [23, 30]
        deletes = String[]
        Juango.execute_wrapper((ex, sql, params, ctx) -> (occursin(r"^DELETE .*ipheadcount"i, sql) && push!(deletes, sql); ex(sql, params))) do
            publish!(rev)
        end
        @test isempty(deletes)                         # (the children it keeps are updated, not deleted and inserted again)
        hcs3 = collect(order_by(get(objects(IPX.IpHeadCountPage); id = page.id).head_counts, "custom_id"))
        @test [(h.custom_id, h.head_count) for h in hcs3] == [(hcs2[1].custom_id, 24), (hcs2[2].custom_id, 30)]
    end
end

# --- custom page form classes (base_form_class) --------------------------------------------------------------------------

@testset "wagtail test_edit_page: EventPageForm (test_non_field_error, test_field_and_non_field_error)" begin
    christmas_formsets = Dict{String,Any}("$n-$k" => "0" for n in ("carousel_items", "speakers", "related_links", "head_counts")
                                          for k in ("TOTAL_FORMS", "INITIAL_FORMS", "MIN_NUM_FORMS", "MAX_NUM_FORMS"))
    cms_block() do
        christmas_page = get(objects(CT.EventPage); slug = "christmas")
        c = ip_login()
        # test_non_field_error
        post_data = merge(Dict{String,Any}("title" => "Christmas", "date_from" => "2017-12-25", "date_to" => "2017-12-24", "slug" => "christmas",
                                           "audience" => "public", "location" => "The North Pole", "cost" => "Free"), christmas_formsets)
        r = post(c, ip_url("edit"; page_id = christmas_page.id), post_data)
        @test r.status == 200
        @test occursin("The page could not be saved due to validation errors", text(r))
        @test length(findall("<li>The end date must be after the start date</li>", text(r))) == 1
        # test_field_and_non_field_error (Wagtail lists them in its header message; here the field's error is by its field)
        r = post(c, ip_url("edit"; page_id = christmas_page.id), merge(post_data, Dict("title" => "")))
        @test r.status == 200
        @test occursin("The end date must be after the start date", text(r))
        @test occursin("This field is required", text(r))
        # the dates the right way round: saved
        r = post(c, ip_url("edit"; page_id = christmas_page.id), merge(post_data, Dict("date_to" => "2017-12-26")))
        @test r.status == 302
        # the create view uses it too
        events = page_at("/home/events/")
        r = post(c, ip_url("add"; app = "cmstests", model = "eventpage", parent_page_id = events.id),
                 merge(post_data, Dict("slug" => "new-christmas")))
        @test r.status == 200 && occursin("<li>The end date must be after the start date</li>", text(r))
        @test !exists(filter(objects(CT.EventPage); slug = "new-christmas"))
        # the JSON response's validation error
        r = post(c, ip_url("edit"; page_id = christmas_page.id), post_data; headers = Dict("Accept" => "application/json"))
        @test r.status == 400 && Juango.JSON.parse(text(r))["error_code"] == "validation_error"
    end
end

@testset "wagtail test_edit_handlers: TestPageEditHandlers (form classes)" begin
    cms_block() do
        # test_get_form_without_model / test_get_form_for_page_with_custom_base (ValidatedPageForm's clean_foo)
        @test base_form_class(CT.SimplePage) isa AdminFormClass
        @test base_form_class(IPX.IpValidatedPage).name == "ValidatedPageForm"
        root = get(objects(Page); id = 2)
        f = page_form(IPX.IpValidatedPage; data = Dict("title" => "V", "slug" => "v", "foo" => "baz"), parent_page = root)
        @test !page_form_valid(f) && JuangoCMS.plain_form(f).errors[:foo] == ["Field foo must be bar"]
        f = page_form(IPX.IpValidatedPage; data = Dict("title" => "V", "slug" => "v", "foo" => "bar"), parent_page = root)
        @test page_form_valid(f)
        c = ip_login()
        r = post(c, ip_url("add"; app = "cmstests", model = "ipvalidatedpage", parent_page_id = root.id),
                 merge(Dict{String,Any}("title" => "V", "slug" => "v", "foo" => "baz"), IP_COMMENTS))
        @test r.status == 200 && occursin("Field foo must be bar", text(r))
        # (test_create_page.py test_custom_validation: "superbar" passes for the superuser the form is for, `form_for_user`)
        @test !exists(filter(objects(Page); slug = "hello-world"))
        r = post(c, ip_url("add"; app = "cmstests", model = "ipvalidatedpage", parent_page_id = root.id),
                 merge(Dict{String,Any}("title" => "New page!", "slug" => "hello-world", "foo" => "superbar"), IP_COMMENTS))
        p = first(filter(objects(Page); slug = "hello-world"))
        @test p !== nothing && r.status == 302 && Juango.getheader(r, "Location") == ip_url("edit"; page_id = p.id)
        # (the form's user: the editor's in the views, `for_user` or `form_user` given; not a superuser's, "superbar" fails)
        editor = cms_user("ip-validated-editor")
        f = page_form(IPX.IpValidatedPage; data = Dict("title" => "V", "slug" => "v", "foo" => "superbar"), parent_page = root, for_user = editor)
        @test form_for_user(f) === editor && !page_form_valid(f) && JuangoCMS.plain_form(f).errors[:foo] == ["Field foo must be bar"]
        su = cms_user("ip-validated-super"; superuser = true)
        f = page_form(IPX.IpValidatedPage; data = Dict("title" => "V", "slug" => "v", "foo" => "superbar"), parent_page = root, for_user = su)
        @test page_form_valid(f)
        @test form_for_user(page_form(IPX.IpValidatedPage; parent_page = root, for_user = nothing, form_user = su)) === su
        # test_check_invalid_base_form_class (wagtailadmin.E001; Wagtail's E002 is about edit handler form classes, which
        # JuangoCMS hasn't)
        @test !any(m -> m.id == "wagtailadmin.E001", Juango.run_checks(; tags = [:admin], app_labels = ["cmstests"]))
        IPX.IP_BAD_FORM_CLASS[] = true
        try
            errs = [m for m in Juango.run_checks(; tags = [:admin], app_labels = ["cmstests"]) if m.level === :error]
            @test [(m.id, m.msg) for m in errs] == [("wagtailadmin.E001", "IpValidatedPage.base_form_class does not extend WagtailAdminPageForm")]
            @test occursin("returns an AdminFormClass", something(errs[1].hint, ""))
            @test JuangoCMS.page_form_class(IPX.IpValidatedPage) === JuangoCMS.DEFAULT_ADMIN_FORM_CLASS   # (the default form class meanwhile)
        finally
            IPX.IP_BAD_FORM_CLASS[] = false
        end
        # (Wagtail's TestCompareRevisionsWithNonModelField test_base_form_class_used: a field the form class adds, shown)
        r = get(c, ip_url("add"; app = "cmstests", model = "ipformclassadditionalfieldpage", parent_page_id = root.id))
        m = match(r"<input[^>]*name=\"code\"[^>]*>", text(r))
        @test m !== nothing && all(a -> occursin(a, m.match), ("type=\"text\"", "id=\"id_code\"", "maxlength=\"5\"", "required"))
        @test occursin("Enter SMS authentication code", text(r))
        data = merge(Dict{String,Any}("title" => "A Statement", "slug" => "a-statement", "location" => "Early Morning Cafe", "code" => ""), IP_COMMENTS)
        r = post(c, ip_url("add"; app = "cmstests", model = "ipformclassadditionalfieldpage", parent_page_id = root.id), data)
        @test r.status == 200
        r = post(c, ip_url("add"; app = "cmstests", model = "ipformclassadditionalfieldpage", parent_page_id = root.id),
                 merge(data, Dict("code" => "12345", "action-publish" => "Publish")))
        @test r.status == 302
        p = get(objects(IPX.IpFormClassAdditionalFieldPage); slug = "a-statement")
        @test p.location == "Early Morning Cafe" && !haskey(ip_latest_rev(p).content, "code")
    end
end

# --- the panel checks ---------------------------------------------------------------------------------------------------

@testset "wagtail test_edit_handlers: TestInlinePanelRelatedModelPanelConfigChecks" begin
    msgs = [m for m in Juango.run_checks(; tags = [:panels], app_labels = ["cmstests"]) if m.id == "wagtailadmin.W002"]
    by(name) = [m for m in msgs if startswith(m.msg, name * ".")]
    # test_page_with_inline_model_with_tabbed_panel_only
    w = by("IpCheckSettingsSpeaker")
    @test [(m.level, m.msg) for m in w] == [(:warning, "IpCheckSettingsSpeaker.settings_panels will have no effect on InlinePanel model editing")]
    @test w[1].hint == "Ensure that IpCheckSettingsSpeaker uses `panels` instead of `settings_panels`.\nThere are no tabs on non-Page model editing within InlinePanels."
    # test_page_with_inline_model_with_two_tabbed_panels
    @test Set(m.msg for m in by("IpCheckTwoTabSpeaker")) == Set(["IpCheckTwoTabSpeaker.content_panels will have no effect on InlinePanel model editing",
                                                                  "IpCheckTwoTabSpeaker.promote_panels will have no effect on InlinePanel model editing"])
    # test_page_with_inline_model_with_edit_handler
    @test isempty(by("IpCheckHandlerSpeaker"))
    # (each once, however many pages have the InlinePanel)
    @test length(msgs) == length(unique(m.msg for m in msgs))
end

@testset "wagtail test_snippet_models: TestPanelConfigurationChecks" begin
    # test_model_with_single_tabbed_panel_only (the snippets' check, for a model that isn't registered here)
    w = JuangoCMS.check_panels_in_model(IPX.IpCheckSnippet, "snippets")
    @test [(m.id, m.msg) for m in w] == [("wagtailadmin.W002", "IpCheckSnippet.content_panels will have no effect on snippets editing")]
    @test w[1].hint == "Ensure that IpCheckSnippet uses `panels` instead of `content_panels` or set up an `edit_handler` if you want a " *
                       "tabbed editing interface.\nThere are no default tabs on non-Page models so there will be no Content tab for the content_panels to render in."
    @test isempty(JuangoCMS.check_panels_in_model(IPX.IpCheckHandlerSpeaker, "snippets"))
    @test isempty(JuangoCMS.check_panels_in_model(CT.Advert, "snippets"))
end
