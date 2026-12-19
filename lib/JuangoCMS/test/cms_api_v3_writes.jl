# The v3 API's writes to StreamFields and child relations, `api_base_form_class`, translations (`?locale`,
# `?translation_of`, copy_for_translation) and the OpenAPI schema and docs: Wagtail's tests from
# wagtail/snippets/tests/test_api_v3 (test_create's and test_update's WithRelations classes, test_listing's
# TranslationFilter, test_actions' CopyForTranslation) and wagtail/api/v3/tests (test_form_data, test_schema_discovery,
# test_streamfield_schemas, test_foreign_key_schemas). UUIDSnippetWithRelations is V3WriteTests.V3RelSnippet (with its
# StreamField, sections and API form); FullFeaturedSnippet's translations are TR.TranslatableSnippet's (JuangoCMS's
# FullFeaturedSnippet isn't translatable). Helpers are named v3_.
# julia --project=test lib/JuangoCMS/test/cms_api_v3_writes.jl   (from Juango's root; see test/setup.jl)
@isdefined(V3_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_v3_setup.jl"))
@isdefined(TR_SETUP_DONE) || include(joinpath(@__DIR__, "cms_i18n_setup.jl"))

module V3WriteTests
using Juango, JuangoCMS
"Wagtail's UUIDSnippetWithRelations: a UUID key, rich text, an image, a StreamField of each kind of block, sections."
@model struct V3RelSnippet
    uuid = UUIDField(primary_key = true, default = Juango.uuid4, editable = false)
    text = CharField(max_length = 255)
    subtitle = CharField(max_length = 255, blank = true)
    intro = CharField(max_length = 255, blank = true)
    rich_body = RichTextField(blank = true, features = ["image", "italic", "link", "embed"])
    feed_image = ForeignKey(JuangoCMS.Image; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    body = StreamField([
        :text => CharBlock(),
        :rich_text => RichTextBlock(),
        :image => ImageChooserBlock(),
        :product => StructBlock([:name => CharBlock(), :price => CharBlock()]),
        :raw_html => RawHTMLBlock(),
        :books => StreamBlock([:title => CharBlock(), :author => CharBlock()]),
        :title_list => ListBlock(CharBlock()),
        :image_with_alt => ImageBlock()]; blank = true)
    Meta(app_label = "cmstests", table = "cmstests_v3relsnippet", verbose_name = "UUIDSnippetWithRelations")
end
Juango.tattr(s::V3RelSnippet, ::Val{:display_text}) = isempty(s.subtitle) ? s.text : "$(s.text) ($(s.subtitle))"
"Wagtail's UUIDSnippetWithRelationsSection: a link (a document or a URL) is required."
@model struct V3RelSection
    snippet = ParentalKey(V3RelSnippet; related_name = :sections, on_delete = :CASCADE)
    caption = CharField(max_length = 255, blank = true)
    link_external = URLField(blank = true)
    link_document = ForeignKey(JuangoCMS.Document; null = true, blank = true, on_delete = :CASCADE, related_name = "+")
    internal_note = CharField(max_length = 255, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_v3relsection")
end
function Juango.clean(s::V3RelSection)
    s.link_document_id === nothing && isempty(something(s.link_external, "")) &&
        throw(ValidationError("You must provide a related document or an external URL"))
    nothing
end
JuangoCMS.model_panels(::Type{V3RelSection}) = Any[FieldPanel(:caption), FieldPanel(:link_external), FieldPanel(:link_document)]
JuangoCMS.api_fields(::Type{V3RelSection}) =
    Any[APIField("caption"; writable = true), APIField("link_external"; writable = true), APIField("link_document"; writable = true),
        APIField("internal_note")]
JuangoCMS.model_panels(::Type{V3RelSnippet}) =
    Any[FieldPanel(:text), FieldPanel(:subtitle), FieldPanel(:rich_body), FieldPanel(:feed_image), FieldPanel(:body),
        InlinePanel(:sections; label = "section")]
JuangoCMS.api_fields(::Type{V3RelSnippet}) =
    Any[APIField("text"; writable = true), APIField("subtitle"), APIField("display_text"), APIField("rich_body"; writable = true),
        APIField("feed_image"; writable = true), APIField("body"; writable = true), APIField("sections"; writable = true)]
"Wagtail's UUIDSnippetWithRelationsAPIForm: feed_image is required whenever body is given."
JuangoCMS.api_base_form_class(::Type{V3RelSnippet}) = function (form)
    cd = JuangoCMS.plain_form(form).cleaned_data
    body = get(cd, :body, nothing)
    if body !== nothing && length(body) > 0 && get(cd, :feed_image, nothing) === nothing
        Juango.add_error!(JuangoCMS.plain_form(form), :feed_image, "This field is required when body is given.")
    end
    nothing
end
"Wagtail's AdvertTag (taggit's TaggedItemBase): an advert's tags, a ParentalKey."
@model struct V3AdvertTag <: TaggedItemBase
    content_object = ParentalKey("V3TaggedAdvert"; related_name = :tagged_items, on_delete = :CASCADE)
    Meta(app_label = "cmstests", table = "cmstests_v3adverttag")
end
"Wagtail's testapp Advert, with its tags (a TaggableManager through AdvertTag) and api_fields."
@model struct V3TaggedAdvert
    url = URLField(null = true, blank = true)
    text = CharField(max_length = 255)
    tags = TaggableManager(through = V3AdvertTag, blank = true)
    Meta(app_label = "cmstests", table = "cmstests_v3taggedadvert", verbose_name = "advert")
end
JuangoCMS.model_panels(::Type{V3TaggedAdvert}) = Any[FieldPanel(:url), FieldPanel(:text), FieldPanel(:tags)]
JuangoCMS.api_fields(::Type{V3TaggedAdvert}) = Any[APIField("url"; writable = true), APIField("text"; writable = true), APIField("tags"; writable = true)]
end # module V3WriteTests

const V3W = V3WriteTests
redirect_stdout(devnull) do
    ms = Any[V3W.V3RelSnippet, V3W.V3RelSection, V3W.V3TaggedAdvert, V3W.V3AdvertTag]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end
register_snippet(V3W.V3RelSnippet)
register_snippet(V3W.V3TaggedAdvert)
Juango.update_permissions!(Any[V3W.V3RelSnippet, V3W.V3TaggedAdvert])
JuangoCMS.api_fields(::Type{TR.TranslatableSnippet}) = Any[APIField("text"; writable = true)]

v3_post(c, data) = sx_v3_post(c, sx_v3_list_url(V3W.V3RelSnippet), data)
v3_patch(c, pk, data) = sx_v3_patch(c, sx_v3_detail_url(V3W.V3RelSnippet, pk), data)
v3_document() = create(Document; title = "Test document", file = UploadedFile("test.txt", Vector{UInt8}("hello"); content_type = "text/plain"))
v3_rel(text) = get(objects(V3W.V3RelSnippet); text = text)
v3_sections(s) = collect(order_by(filter(objects(V3W.V3RelSection); snippet_id = s.pk), "id"))
v3_body(s) = sx_v3_reload(s).body
"A V3RelSnippet with a body (`[(type, value), ...]`), saved."
function v3_rel_snippet(text; body = Any[], kw...)
    s = V3W.V3RelSnippet(; text = text, kw...)
    blk = JuangoCMS.stream_block(Juango.findfield(Juango.modelmeta(V3W.V3RelSnippet), :body))
    s.body = JuangoCMS.StreamValue(blk, Any[(t, v) for (t, v) in body])
    save!(s)
    s
end
"A translation test block: i18n on, English and French, the simple translation app (its permission) installed."
v3_tr_block(f) = sx_v3_block(; fixture = true, WAGTAIL_I18N_ENABLED = true, WAGTAIL_CONTENT_LANGUAGES = [("en", "English"), ("fr", "French")]) do
    override_settings(; INSTALLED_APPS = vcat(collect(Juango.settings.INSTALLED_APPS), ["cmslocales", "cmssimpletranslation"])) do
        f()
    end
end
function v3_tr_user(username, codenames...; submit::Bool = false)
    u = cms_user(username)
    for code in codenames
        Juango.add!(u.user_permissions, get(objects(Juango.Permission); content_type__app_label = "snippetstests", codename = code))
    end
    submit && Juango.add!(u.user_permissions, get(objects(Juango.Permission); codename = "submit_translation"))
    u
end
v3_ids(r) = [x["id"] for x in sx_v3_json(r)["items"]]

@testset "v3 API writes, translations and schema" begin

@testset "TestV3SnippetCreateWithRelations" begin
    sx_v3_block(; fixture = true) do
        c, _ = sx_v3_superclient()
        # test_create_with_uuid_primary_key
        r = v3_post(c, Dict("text" => "Hello"))
        @test r.status == 201
        d = sx_v3_json(r)
        # (the key is shown under its own name, as Wagtail's: "uuid", and no "id")
        @test d["uuid"] == string(v3_rel("Hello").pk) && !haskey(d, "id")
        # test_create_with_foreign_key_field_omitted_is_null
        @test v3_rel("Hello").feed_image_id === nothing
        image = sx_v3_image()
        # test_create_with_foreign_key_field
        @test v3_post(c, Dict("text" => "Hello fk", "feed_image_id" => image.id)).status == 201
        @test v3_rel("Hello fk").feed_image_id == image.id
        # test_create_with_unknown_foreign_key_id_returns_422
        sx_v3_problem(v3_post(c, Dict("text" => "Hello", "feed_image_id" => 999999)); status = 422,
                      errors = [Dict("type" => "invalid_choice", "loc" => ["feed_image"],
                                     "msg" => "Select a valid choice. That choice is not one of the available choices.")])
        # test_create_with_streamfield
        r = v3_post(c, Dict("text" => "Hello sf", "feed_image_id" => image.id, "body" => [Dict("type" => "text", "value" => "hello world")]))
        @test r.status == 201
        s = v3_rel("Hello sf")
        @test length(s.body) == 1 && JuangoCMS.block_type(s.body[1]) == "text" && s.body[1].value == "hello world"
        # test_create_with_various_streamfield_block_types
        cases = Any[
            ("text", "hello streamfield", v -> v == "hello streamfield", v -> v == "hello streamfield"),
            ("product", Dict("name" => "Widget", "price" => "9.99"), v -> v["name"] == "Widget" && v["price"] == "9.99",
             v -> v == Dict("name" => "Widget", "price" => "9.99")),
            ("raw_html", "<div>raw</div>", v -> string(v) == "<div>raw</div>", v -> v == "<div>raw</div>"),
            ("books", [Dict("type" => "title", "value" => "Dune"), Dict("type" => "author", "value" => "Frank Herbert")],
             v -> JuangoCMS.block_type(v[1]) == "title" && v[1].value == "Dune" && JuangoCMS.block_type(v[2]) == "author" && v[2].value == "Frank Herbert",
             v -> all(x -> !isempty(x["id"]), v) &&
                  [Dict(k => x for (k, x) in i if k != "id") for i in v] ==
                  [Dict("type" => "title", "value" => "Dune"), Dict("type" => "author", "value" => "Frank Herbert")]),
            ("title_list", ["First", "Second", "Third"], v -> collect(v) == ["First", "Second", "Third"], v -> v == ["First", "Second", "Third"]),
            ("image", image.id, v -> v.pk == image.id, v -> v == image.id),
            ("image_with_alt", Dict("image" => image.id, "decorative" => false, "alt_text" => "A test image"),
             v -> v.pk == image.id && v.contextual_alt_text == "A test image",
             v -> v == Dict("image" => image.id, "decorative" => false, "alt_text" => "A test image")),
        ]
        for (block_type, input, db_ok, api_ok) in cases
            text_ = "Hello $block_type"
            r = v3_post(c, Dict("text" => text_, "feed_image_id" => image.id, "body" => [Dict("type" => block_type, "value" => input)]))
            r.status == 201 || println(block_type, ": ", text(r))
            @test r.status == 201
            r.status == 201 || continue
            s = v3_rel(text_)
            @test JuangoCMS.block_type(s.body[1]) == block_type
            @test db_ok(s.body[1].value)
            blocks = sx_v3_json(r)["body"]
            @test length(blocks) == 1 && blocks[1]["type"] == block_type && !isempty(blocks[1]["id"])
            ok = api_ok(blocks[1]["value"])
            ok || println(block_type, " api value: ", blocks[1]["value"])
            @test ok
        end
        # test_create_with_rich_text_block
        @test v3_post(c, Dict("text" => "Hello rt", "feed_image_id" => image.id,
                              "body" => [Dict("type" => "rich_text", "value" => "<p>hello <b>world</b></p>")])).status == 201
        s = v3_rel("Hello rt")
        @test JuangoCMS.block_type(s.body[1]) == "rich_text" && occursin("hello <b>world</b>", string(s.body[1].value))
        # test_create_with_invalid_streamfield_block_type_returns_422
        sx_v3_problem(v3_post(c, Dict("text" => "Hello", "body" => [Dict("type" => "not_a_real_block", "value" => "x")])); status = 422,
                      errors = [Dict("msg" => "body: unrecognised block type 'not_a_real_block'")])
        # test_create_with_child_relations
        document = v3_document()
        r = v3_post(c, Dict("text" => "Hello sections", "sections" => [Dict("caption" => "First", "link_external" => "http://example.com/1"),
                                                                        Dict("caption" => "Second", "link_document_id" => document.id)]))
        r.status == 201 || println(text(r))
        @test r.status == 201
        secs = v3_sections(v3_rel("Hello sections"))
        @test length(secs) == 2 && secs[1].caption == "First" && secs[2].link_document_id == document.id
        # (and the response lists them)
        @test [x["caption"] for x in sx_v3_json(r)["sections"]] == ["First", "Second"]
        # test_create_with_child_relation_missing_link_returns_422
        sx_v3_problem(v3_post(c, Dict("text" => "Hello", "sections" => [Dict("caption" => "No link")])); status = 422,
                      errors = [Dict("type" => "invalid", "loc" => ["sections", 0, "__all__"],
                                     "msg" => "You must provide a related document or an external URL")])
    end
end

@testset "TestV3SnippetCreateWithRelationsFieldFiltering" begin
    sx_v3_block(; fixture = true) do
        c, _ = sx_v3_superclient()
        # test_create_with_non_writable_api_field_ignores_it
        @test v3_post(c, Dict("text" => "A", "subtitle" => "should be ignored")).status == 201
        @test v3_rel("A").subtitle == ""
        # test_create_with_field_not_in_api_fields_ignores_it
        @test v3_post(c, Dict("text" => "B", "intro" => "should be ignored")).status == 201
        @test v3_rel("B").intro == ""
        # test_create_with_non_model_field_in_api_fields_ignores_it
        @test v3_post(c, Dict("text" => "C", "display_text" => "should be ignored")).status == 201
        @test Juango.tattr(v3_rel("C"), Val(:display_text)) == "C"
        # test_create_with_non_writable_api_field_in_inline_model_ignores_it
        @test v3_post(c, Dict("text" => "D", "sections" => [Dict("caption" => "First", "link_external" => "http://example.com",
                                                                 "internal_note" => "should be ignored")])).status == 201
        @test only(v3_sections(v3_rel("D"))).internal_note == ""
        # test_create_with_rich_text_field
        @test v3_post(c, Dict("text" => "E", "rich_body" => "<p>hello</p>")).status == 201
        @test occursin("hello", string(v3_rel("E").rich_body))
        # test_api_base_form_class
        sx_v3_problem(v3_post(c, Dict("text" => "F", "body" => [Dict("type" => "text", "value" => "hi")])); status = 422,
                      errors = [Dict("type" => "invalid", "loc" => ["feed_image"], "msg" => "This field is required when body is given.")])
        @test first(filter(objects(V3W.V3RelSnippet); text = "F")) === nothing
    end
end

@testset "TestV3SnippetCreate and TestV3SnippetUpdate: tags (#457)" begin
    sx_v3_block(; fixture = true) do
        c, _ = sx_v3_superclient()
        url = sx_v3_list_url(V3W.V3TaggedAdvert)
        advert(text) = get(objects(V3W.V3TaggedAdvert); text = text)
        # test_superuser_can_create (Advert's keys: its tags among them)
        r = sx_v3_post(c, url, Dict("text" => "New advert", "url" => "https://wagtail.org"))
        @test r.status == 201
        @test Set(keys(sx_v3_json(r))) == Set(["id", "url", "text", "tags", "meta"]) && sx_v3_json(r)["tags"] == []
        # (created with tags: the through model's rows)
        r = sx_v3_post(c, url, Dict("text" => "Tagged advert", "tags" => ["Shakespeare, William", "Poetry"]))
        @test r.status == 201
        a = advert("Tagged advert")
        @test tag_names(a) == ["Poetry", "Shakespeare, William"] && count(filter(V3W.V3AdvertTag; content_object_id = a.pk)) == 2
        @test sort(sx_v3_json(r)["tags"]) == ["Poetry", "Shakespeare, William"]
        # (the update replaces them; omitted, they're untouched; an empty list clears them)
        r = sx_v3_patch(c, sx_v3_detail_url(V3W.V3TaggedAdvert, a.pk), Dict("tags" => ["Sonnets"]))
        @test r.status == 200 && sx_v3_json(r)["tags"] == ["Sonnets"]
        @test tag_names(advert("Tagged advert")) == ["Sonnets"]
        @test sx_v3_patch(c, sx_v3_detail_url(V3W.V3TaggedAdvert, a.pk), Dict("text" => "Renamed advert")).status == 200
        @test tag_names(advert("Renamed advert")) == ["Sonnets"]
        @test sx_v3_patch(c, sx_v3_detail_url(V3W.V3TaggedAdvert, a.pk), Dict("tags" => [])).status == 200
        @test tag_names(advert("Renamed advert")) == String[] && count(objects(V3W.V3AdvertTag)) == 0
        # (the detail and the listing show them)
        add_tags!(advert("Renamed advert"), "alpha", "beta")
        @test sx_v3_json(get(c, sx_v3_detail_url(V3W.V3TaggedAdvert, a.pk)))["tags"] == ["alpha", "beta"]
        items = sx_v3_json(get(c, url))["items"]
        @test only(x for x in items if x["id"] == a.pk)["tags"] == ["alpha", "beta"]
        # (not a list: a 422)
        sx_v3_problem(sx_v3_patch(c, sx_v3_detail_url(V3W.V3TaggedAdvert, a.pk), Dict("tags" => "alpha")); status = 422)
    end
end

@testset "TestV3SnippetUpdateWithRelations" begin
    sx_v3_block(; fixture = true) do
        c, _ = sx_v3_superclient()
        image = sx_v3_image()
        # test_omitted_non_blank_extra_field_does_not_fail_validation
        s = v3_rel_snippet("Original")
        @test v3_patch(c, s.pk, Dict("feed_image_id" => image.id)).status == 200
        s = sx_v3_reload(s)
        @test s.text == "Original" && s.feed_image_id == image.id
        # test_omitted_field_is_left_untouched
        s = v3_rel_snippet("Original 2"; intro = "the intro")
        @test v3_patch(c, s.pk, Dict("text" => "New title")).status == 200
        s = sx_v3_reload(s)
        @test s.text == "New title" && s.intro == "the intro"
        # test_update_with_non_writable_api_field_ignores_it
        s = v3_rel_snippet("Original 3"; subtitle = "Original subtitle")
        @test v3_patch(c, s.pk, Dict("subtitle" => "should be ignored")).status == 200
        @test sx_v3_reload(s).subtitle == "Original subtitle"
        # test_update_with_foreign_key_field_omitted_is_untouched
        s = v3_rel_snippet("Hello"; feed_image_id = image.id)
        @test v3_patch(c, s.pk, Dict("text" => "Updated")).status == 200
        @test sx_v3_reload(s).feed_image_id == image.id
        # test_update_with_foreign_key_field_set_to_null_clears_it
        @test v3_patch(c, s.pk, Dict("feed_image_id" => nothing)).status == 200
        @test sx_v3_reload(s).feed_image_id === nothing
        # test_update_with_streamfield
        s = v3_rel_snippet("SF"; feed_image_id = image.id, body = [("text", "hello world")])
        @test v3_patch(c, s.pk, Dict("feed_image_id" => image.id, "body" => [Dict("type" => "text", "value" => "updated")])).status == 200
        @test v3_body(s)[1].value == "updated"
        # test_update_without_block_id_regenerates_it
        s = v3_rel_snippet("SF2"; feed_image_id = image.id, body = [("text", "original")])
        original_id = s.body[1].id
        @test v3_patch(c, s.pk, Dict("feed_image_id" => image.id, "body" => [Dict("type" => "text", "value" => "updated")])).status == 200
        @test v3_body(s)[1].value == "updated" && v3_body(s)[1].id != original_id
        # test_update_with_block_id_preserves_it
        s = v3_rel_snippet("SF3"; feed_image_id = image.id, body = [("text", "original")])
        original_id = s.body[1].id
        @test v3_patch(c, s.pk, Dict("feed_image_id" => image.id,
                                     "body" => [Dict("type" => "text", "value" => "updated", "id" => original_id)])).status == 200
        @test v3_body(s)[1].value == "updated" && v3_body(s)[1].id == original_id
        # test_update_with_streamfield_diffing
        s = v3_rel_snippet("SF4"; feed_image_id = image.id, body = [("text", "first"), ("text", "second"), ("text", "third")])
        first_id, second_id, third_id = (b.id for b in s.body)
        @test v3_patch(c, s.pk, Dict("feed_image_id" => image.id,
                                     "body" => [Dict("type" => "text", "value" => "third updated", "id" => third_id),
                                                Dict("type" => "text", "value" => "first updated", "id" => first_id),
                                                Dict("type" => "text", "value" => "new block")])).status == 200
        b = v3_body(s)
        @test length(b) == 3
        @test b[1].value == "third updated" && b[1].id == third_id
        @test b[2].value == "first updated" && b[2].id == first_id
        @test b[3].value == "new block" && !(b[3].id in (first_id, second_id, third_id))
        # test_update_with_rich_text_block
        s = v3_rel_snippet("SF5"; feed_image_id = image.id, body = [("rich_text", JuangoCMS.RichText("<p>original</p>"))])
        @test v3_patch(c, s.pk, Dict("feed_image_id" => image.id,
                                     "body" => [Dict("type" => "rich_text", "value" => "<p>updated <b>text</b></p>")])).status == 200
        @test occursin("updated <b>text</b>", string(v3_body(s)[1].value))
        # test_update_with_child_relations_replaces_them
        s = v3_rel_snippet("CR")
        create(V3W.V3RelSection; snippet_id = s.pk, caption = "Old", link_external = "http://example.com/old")
        r = v3_patch(c, s.pk, Dict("sections" => [Dict("caption" => "New", "link_external" => "http://example.com/new")]))
        r.status == 200 || println(text(r))
        @test r.status == 200
        secs = v3_sections(s)
        @test length(secs) == 1 && secs[1].caption == "New"
        # test_update_with_child_relation_id_edits_in_place
        s = v3_rel_snippet("CR2")
        item = create(V3W.V3RelSection; snippet_id = s.pk, caption = "Old", link_external = "http://example.com/old")
        @test v3_patch(c, s.pk, Dict("sections" => [Dict("id" => item.id, "caption" => "Edited",
                                                         "link_external" => "http://example.com/old")])).status == 200
        secs = v3_sections(s)
        @test length(secs) == 1 && secs[1].id == item.id && secs[1].caption == "Edited"
        # test_update_with_child_relation_unknown_id_is_treated_as_new
        s = v3_rel_snippet("CR3")
        item = create(V3W.V3RelSection; snippet_id = s.pk, caption = "Old", link_external = "http://example.com/old")
        @test v3_patch(c, s.pk, Dict("sections" => [Dict("id" => item.id + 999, "caption" => "New",
                                                         "link_external" => "http://example.com/new")])).status == 200
        secs = v3_sections(s)
        @test length(secs) == 1 && secs[1].id != item.id && secs[1].id != item.id + 999 && secs[1].caption == "New"
        # test_child_relations_untouched_when_omitted
        s = v3_rel_snippet("CR4")
        create(V3W.V3RelSection; snippet_id = s.pk, caption = "Kept", link_external = "http://example.com/kept")
        @test v3_patch(c, s.pk, Dict("text" => "Updated CR4")).status == 200
        secs = v3_sections(s)
        @test length(secs) == 1 && secs[1].caption == "Kept"
        # test_update_with_child_relation_new_item_via_document_fk
        document = v3_document()
        s = v3_rel_snippet("CR5")
        @test v3_patch(c, s.pk, Dict("sections" => [Dict("caption" => "Sec", "link_document_id" => document.id)])).status == 200
        @test only(v3_sections(s)).link_document_id == document.id
        # test_unknown_pk_returns_404
        sx_v3_problem(v3_patch(c, "00000000-0000-0000-0000-000000000000", Dict("text" => "Updated")); status = 404,
                      detail_contains = "No V3RelSnippet matches the given query.")
    end
end

# --- wagtail/api/v3/tests/test_form_data.py: the StreamField values' checks -------------------------------------------------

@testset "TestToNativeBlockValue" begin
    sx_v3_block(; fixture = true) do
        c, _ = sx_v3_superclient()
        image = sx_v3_image()
        bad(body, msg) = sx_v3_problem(v3_post(c, Dict("text" => "X", "feed_image_id" => image.id, "body" => body)); status = 422,
                                       errors = [Dict("msg" => msg)])
        # test_non_object_block
        bad(["not an object"], "body: block 0 must be an object")
        # test_missing_value
        bad([Dict("type" => "text")], "body: block 0 has no value")
        # test_nested_unknown_type
        bad([Dict("type" => "books", "value" => [Dict("type" => "nope", "value" => "x")])], "body-0-value: unrecognised block type 'nope'")
        # test_struct_value_must_be_object
        bad([Dict("type" => "product", "value" => "Widget")], "body-0-value: value must be an object")
        # (an invalid value: a block's own message, as a form's)
        r = v3_post(c, Dict("text" => "X", "feed_image_id" => image.id, "body" => [Dict("type" => "text", "value" => "")]))
        @test r.status == 422
        @test first(filter(objects(V3W.V3RelSnippet); text = "X")) === nothing
    end
end

# --- translations: wagtail/snippets/tests/test_api_v3/test_listing.py, test_actions.py -------------------------------------

@testset "TestV3SnippetListingTranslationFilter" begin
    v3_tr_block() do
        c, _ = sx_v3_superclient()
        en, fr = tr_locale("en"), tr_locale("fr")
        T = TR.TranslatableSnippet
        list(; kw...) = get(c, sx_v3_list_url(T) * "?" * join(["$k=$v" for (k, v) in kw], "&"))
        english = create(T; text = "English", locale_id = en.id)
        french = create(T; text = "French", locale_id = fr.id)
        # test_locale_filter
        r = list(locale = "fr")
        @test r.status == 200 && v3_ids(r) == [french.id]
        # test_locale_omitted_returns_all
        @test sx_v3_json(get(c, sx_v3_list_url(T)))["count"] == 2
        # test_unknown_locale_returns_404
        sx_v3_problem(list(locale = "de"); status = 404)
        # test_locale_on_non_translatable_type_gives_error
        sx_v3_problem(get(c, sx_v3_list_url(CT.Advert) * "?locale=fr"); status = 422, detail_contains = "Validation failed",
                      errors = [Dict("type" => "assertion_error", "loc" => ["locale"], "msg" => "Advert is not translatable.")])
        # test_translation_of_filter
        french2 = create(T; text = "French 2", locale_id = fr.id, translation_key = english.translation_key)
        r = list(translation_of = english.id)
        @test v3_ids(r) == [french2.id]
        # test_translation_of_unknown_snippet_gives_422
        sx_v3_problem(list(translation_of = 100000); status = 422, detail_contains = "Validation failed",
                      errors = [Dict("type" => "does_not_exist", "loc" => ["translation_of"],
                                     "msg" => "No TranslatableSnippet matches the given translation_of value.")])
        # test_translation_of_on_non_translatable_type_gives_error
        advert = create(CT.Advert; text = "Hi")
        sx_v3_problem(get(c, sx_v3_list_url(CT.Advert) * "?translation_of=$(advert.id)"); status = 422,
                      errors = [Dict("type" => "assertion_error", "loc" => ["translation_of"], "msg" => "Advert is not translatable.")])
        # (test_locale_filter_with_search, test_translation_of_filter_with_search: TranslatableSnippet has no search fields)
    end
end

@testset "TestV3SnippetCopyForTranslation" begin
    v3_tr_block() do
        tr_locale("en"); french = tr_locale("fr")
        T = TR.TranslatableSnippet
        url(pk; type = sx_v3_label(T)) = sx_v3_url("snippets_actions_copy_for_translation"; type = type, pk = string(pk))
        en = get(objects(Locale); language_code = "en")
        # test_requires_submit_translation_permission
        c = sx_v3_client(v3_tr_user("tr-a", "add_translatablesnippet", "change_translatablesnippet"))
        snippet = create(T; text = "Src", locale_id = en.id)
        sx_v3_problem(sx_v3_post(c, url(snippet.id), Dict("locale" => "fr")); status = 403)
        # test_requires_change_permission_on_source_snippet
        c = sx_v3_client(v3_tr_user("tr-b", "add_translatablesnippet"; submit = true))
        sx_v3_problem(sx_v3_post(c, url(snippet.id), Dict("locale" => "fr")); status = 403)
        # test_copy_for_translation
        c = sx_v3_client(v3_tr_user("tr-c", "add_translatablesnippet", "change_translatablesnippet"; submit = true))
        r = sx_v3_post(c, url(snippet.id), Dict("locale" => "fr"))
        r.status == 201 || println(text(r))
        @test r.status == 201
        new = get(objects(T); pk = sx_v3_json(r)["id"])
        @test new.locale_id == french.id && new.text == "Src" && new.translation_key == snippet.translation_key
        # test_unknown_locale_returns_404
        c = sx_v3_client(v3_tr_user("tr-d", "add_translatablesnippet"; submit = true))
        sx_v3_problem(sx_v3_post(c, url(snippet.id), Dict("locale" => "de")); status = 404)
        # test_unknown_snippet_returns_404
        sx_v3_problem(sx_v3_post(c, url(999999), Dict("locale" => "fr")); status = 404)
        # test_non_translatable_type_is_rejected
        sc, _ = sx_v3_superclient()
        advert = create(CT.Advert; text = "Hi")
        sx_v3_problem(sx_v3_post(sc, url(advert.id; type = sx_v3_label(CT.Advert)), Dict("locale" => "fr")); status = 422,
                      detail_contains = "Validation failed", errors = [Dict("type" => "literal_error", "loc" => ["path", "type"])])
        # test_disabled_when_i18n_disabled
        override_settings(; WAGTAIL_I18N_ENABLED = false) do
            sx_v3_problem(sx_v3_post(c, url(snippet.id), Dict("locale" => "fr")); status = 404,
                          detail_contains = "Internationalization is not enabled.")
        end
    end
end

# --- the OpenAPI schema and docs: wagtail/api/v3/tests/test_schema_discovery.py, test_streamfield_schemas.py ---------------

@testset "TestV3SchemaDiscovery" begin
    sx_v3_block(; fixture = true) do
        # test_openapi_json_is_served
        r = get(Client(), sx_v3_url("openapi-json"))
        @test r.status == 200
        schema = sx_v3_json(r)
        @test startswith(schema["openapi"], "3.")
        @test schema["info"]["title"] == "Wagtail API" && schema["info"]["version"] == "3.0.0"
        @test haskey(schema["components"]["securitySchemes"], "BearerTokenAuth")
        # test_endpoints_listed
        paths = schema["paths"]
        for p in ("/api/v3/pages/", "/api/v3/pages/{page_id}/", "/api/v3/images/", "/api/v3/documents/{document_id}/",
                  "/api/v3/snippets/{type}/", "/api/v3/snippets/{type}/{pk}/actions/copy_for_translation/")
            @test haskey(paths, p)
        end
        @test paths["/api/v3/images/{image_id}/"]["get"]["operationId"] == "images_detail"
        @test paths["/api/v3/pages/"]["get"]["operationId"] == "pages_list"
        # (public reads may be anonymous, writes need a token)
        @test any(s -> haskey(s, "AllowAnonymous"), paths["/api/v3/pages/"]["get"]["security"])
        @test !any(s -> haskey(s, "AllowAnonymous"), paths["/api/v3/pages/"]["post"]["security"])
        # test_snippet_type_enum
        types = only(p for p in paths["/api/v3/snippets/{type}/"]["get"]["parameters"] if p["name"] == "type")["schema"]["enum"]
        @test sx_v3_label(V3W.V3RelSnippet) in types && sx_v3_label(CT.Advert) in types
        # (a model's read, create and update schemas, from its api_fields)
        schemas = schema["components"]["schemas"]
        rs = schemas["V3RelSnippetSchema"]
        @test haskey(rs["properties"], "uuid") && !haskey(rs["properties"], "id") && haskey(rs["properties"], "body") &&
              haskey(rs["properties"], "sections")
        @test rs["properties"]["body"]["items"]["\$ref"] == "#/components/schemas/StreamBlockSchema"
        cs = schemas["V3RelSnippetCreateSchema"]
        @test Set(keys(cs["properties"])) ⊇ Set(["text", "rich_body", "feed_image", "body", "sections"])
        @test !haskey(cs["properties"], "subtitle") && !haskey(cs["properties"], "intro")
        @test "text" in cs["required"]
        @test haskey(schemas["V3RelSectionChildWriteSchema"]["properties"], "caption")
        @test !haskey(schemas["V3RelSectionChildWriteSchema"]["properties"], "internal_note")
        # (foreign keys' schemas: test_foreign_key_schemas)
        @test haskey(schemas, "ImageForeignKeySchema")
        # test_docs_page_is_served
        r = get(Client(), sx_v3_url("openapi-view"))
        @test r.status == 200 && occursin("swagger-ui", text(r)) && occursin(sx_v3_url("openapi-json"), text(r))
        # (Swagger UI's files: a CDN's by default, ninja's; WAGTAILAPI_SWAGGER_UI_URL a static path or a URL of one's own)
        @test occursin("<script src=\"https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/swagger-ui-bundle.js\"", text(r))
        @test occursin("href=\"https://cdn.jsdelivr.net/npm/swagger-ui-dist@5/swagger-ui.css\"", text(r))
        override_settings(; WAGTAILAPI_SWAGGER_UI_URL = "vendor/swagger-ui/", STATIC_URL = "/static/") do
            t = text(get(Client(), sx_v3_url("openapi-view")))
            @test occursin("src=\"/static/vendor/swagger-ui/swagger-ui-bundle.js\"", t) && !occursin("cdn.jsdelivr", t)
        end
        override_settings(; WAGTAILAPI_SWAGGER_UI_URL = "https://assets.example.com/swagger") do
            t = text(get(Client(), sx_v3_url("openapi-view")))
            @test occursin("src=\"https://assets.example.com/swagger/swagger-ui-bundle.js\"", t)
        end
        # (WAGTAILAPI_SWAGGER_UI_SETTINGS: merged into SwaggerUIBundle's options)
        override_settings(; WAGTAILAPI_SWAGGER_UI_SETTINGS = Dict("deepLinking" => false, "docExpansion" => "none")) do
            t = text(get(Client(), sx_v3_url("openapi-view")))
            m = match(r"SwaggerUIBundle\((\{.*?\})\)"s, t)
            opts = Juango.JSON.parse(m.captures[1])
            @test opts["deepLinking"] == false && opts["docExpansion"] == "none" && opts["dom_id"] == "#swagger-ui" &&
                  endswith(opts["url"], sx_v3_url("openapi-json"))
        end
        # test_docs_disabled
        override_settings(; WAGTAILAPI_DOCS_ENABLED = false) do
            @test get(Client(), sx_v3_url("openapi-json")).status == 404
            @test get(Client(), sx_v3_url("openapi-view")).status == 404
        end
    end
end

end # testset
