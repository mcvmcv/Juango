# The reference index (src/reference_index.jl), with Wagtail's own tests ported: wagtail/tests/test_reference_index.py.
# Wagtail's test classes are the testsets, their test methods comments. Wagtail's `captureOnCommitCallbacks(execute=True)`
# is `ri_capture` (saves update the index in it, when it ends). Left out, each noted where it would be: lazy objects
# (SimpleLazyObject, mock.patch of a verbose name) and exact query counts other than Wagtail's assertNumQueries ones.
# The models Wagtail's tests add to its own (a ParentalKey to Page or EventPage on every page) are RiTests' with
# parents of their own, so other test files' pages keep their child relations.
# Also here: the usage views' tests of wagtail/snippets/tests/test_usage.py and wagtail/admin/tests/pages/
# test_page_usage.py (images' and documents' are in cms_images_admin.jl and cms_documents_admin.jl).
# julia --project=test lib/JuangoCMS/test/cms_references.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))
@isdefined(SN_SETUP_DONE) || include(joinpath(@__DIR__, "cms_snippets_setup.jl"))
@isdefined(FP_SETUP_DONE) || include(joinpath(@__DIR__, "cms_forms_setup.jl"))

# --- Wagtail's test models (wagtail/test/testapp/models.py) -------------------------------------------------------------

module RiTests
using Juango, JuangoCMS
@model struct GenericSnippetPage <: Page
    snippet_content_type = ForeignKey(Juango.ContentType; on_delete = :SET_NULL, null = true, blank = true, related_name = "+")
    snippet_object_id = PositiveIntegerField(null = true, blank = true)
    snippet_content_object = GenericForeignKey(:snippet_content_type, :snippet_object_id)
    Meta(app_label = "ritests", table = "ritests_genericsnippetpage")
end
@model struct GenericSnippetNoIndexPage <: GenericSnippetPage
    Meta(app_label = "ritests", table = "ritests_genericsnippetnoindexpage")
end
JuangoCMS.reference_index_ignore(::Type{GenericSnippetNoIndexPage}) = true
@model struct GenericSnippetNoFieldIndexPage <: GenericSnippetPage
    snippet_content_type_nonindexed = reference_index_ignore!(ForeignKey(Juango.ContentType; on_delete = :SET_NULL, null = true,
                                                                         blank = true, related_name = "+"))
    Meta(app_label = "ritests", table = "ritests_genericsnippetnofieldindexpage")
end
@model struct AdvertWithCustomUUIDPrimaryKey
    advert_id = UUIDField(primary_key = true, default = Juango.uuid4, editable = false)
    url = URLField(null = true, blank = true)
    text = CharField(max_length = 255)
    page = ForeignKey(Page; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(app_label = "ritests", table = "ritests_advertwithcustomuuidprimarykey")
end
Base.show(io::IO, a::AdvertWithCustomUUIDPrimaryKey) = print(io, a.text)
# (Wagtail's ModelWithNullableParentalKey has a ParentalKey to Page, and HeadCountRelatedModelUsingPK one to EventPage:
# here to page types of their own)
@model struct NullableParentPage <: Page
    Meta(app_label = "ritests", table = "ritests_nullableparentpage")
end
@model struct ModelWithNullableParentalKey
    page = ParentalKey(NullableParentPage; blank = true, null = true, related_name = :nullable_children)
    content = RichTextField()
    Meta(app_label = "ritests", table = "ritests_modelwithnullableparentalkey")
end
@model struct HeadCountPage <: Page
    Meta(app_label = "ritests", table = "ritests_headcountpage")
end
@model struct HeadCountRelatedModelUsingPK
    custom_id = AutoField(primary_key = true)
    event_page = ParentalKey(HeadCountPage; on_delete = :CASCADE, related_name = :head_counts)
    related_page = ForeignKey(Page; on_delete = :CASCADE, related_name = :head_count_relations, null = true)
    head_count = IntegerField()
    Meta(app_label = "ritests", table = "ritests_headcountrelatedmodelusingpk")
end
# (Wagtail's PageChooserModel, for the page usage view: indexed, with no edit view)
@model struct PageChooserModel
    page = ForeignKey(Page; on_delete = :CASCADE, related_name = "+", help_text = "help text")
    Meta(app_label = "ritests", table = "ritests_pagechoosermodel")
end
end # module RiTests

const RI = RiTests
const RI_MODELS = Any[RI.GenericSnippetPage, RI.GenericSnippetNoIndexPage, RI.GenericSnippetNoFieldIndexPage,
                      RI.AdvertWithCustomUUIDPrimaryKey, RI.NullableParentPage, RI.ModelWithNullableParentalKey, RI.HeadCountPage,
                      RI.HeadCountRelatedModelUsingPK, RI.PageChooserModel]
redirect_stdout(devnull) do
    Juango.sync_models!(RI_MODELS); append!(PORT_MODELS, RI_MODELS)
end
append!(CMS_EXTRA_TYPES, Any[RI.GenericSnippetPage, RI.GenericSnippetNoIndexPage, RI.GenericSnippetNoFieldIndexPage, RI.NullableParentPage,
                             RI.HeadCountPage])
# (registered as a snippet in Wagtail's tests)
register_reference_index_model!(RI.AdvertWithCustomUUIDPrimaryKey)
register_reference_index_model!(RI.PageChooserModel)

# --- helpers (all named ri_: test files share one process) --------------------------------------------------------------

"Wagtail's get_test_image_file: a white 640×480 PNG."
ri_png(name = "test.png") = UploadedFile(name, JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(640, 480, (255, 255, 255, 255)));
                                         content_type = "image/png")
"Wagtail's get_test_document_file."
ri_doc_file() = UploadedFile("test.txt", Vector{UInt8}("A boring example document"); content_type = "text/plain")
ri_image(title) = create(Image; title = title, file = ri_png())
ri_document(title) = create(Document; title = title, file = ri_doc_file())
ri_ct(x) = get_for_model(x isa Type ? x : typeof(x))
"Wagtail's `set(qs.values_list(\"to_content_type\", \"to_object_id\", \"model_path\", \"content_path\"))`."
ri_refset(qs) = Set((Int(a), string(b), string(c), string(d))
                    for (a, b, c, d) in values_list(qs, :to_content_type_id, :to_object_id, :model_path, :content_path))
ri_event_page(; kw...) = CT.EventPage(; location = "the moon", audience = "public", cost = "free", kw...)
ri_home() = get(objects(Page); id = 2)
ri_rebuild() = call_command("rebuild_references_index"; stdout = IOBuffer())

"TestCreateOrUpdateForObject's setUp: three images, an event page with a feed image and three carousel items."
function ri_create_setup()
    s = ri_capture() do
        feed, img1, img2 = ri_image("Test feed image"), ri_image("Test image 1"), ri_image("Test image 2")
        ep = ri_event_page(; title = "Event page", slug = "event-page", date_from = Date(2001, 1, 1), feed_image = feed)
        ep.carousel_items = [CT.EventPageCarouselItem(; caption = "1234567", image = img1, sort_order = 1),
                             CT.EventPageCarouselItem(; caption = "7654321", image = img2, sort_order = 2),
                             CT.EventPageCarouselItem(; caption = "abcdefg", image = img1, sort_order = 3)]
        root = ri_home()
        add_child!(root, ep)
        (; feed, img1, img2, ep, root)
    end
    ict = ri_ct(Image).id
    item(i) = get(s.ep.carousel_items; sort_order = i).id
    expected = Set([(ict, string(s.feed.pk), "feed_image", "feed_image"),
                    (ict, string(s.img1.pk), "carousel_items.item.image", "carousel_items.$(item(1)).image"),
                    (ict, string(s.img2.pk), "carousel_items.item.image", "carousel_items.$(item(2)).image"),
                    (ict, string(s.img1.pk), "carousel_items.item.image", "carousel_items.$(item(3)).image")])
    (; s..., ict, expected)
end

# --- the tests ----------------------------------------------------------------------------------------------------------

@testset "TestCreateOrUpdateForObject" begin
    cms_block() do
        s = ri_create_setup()
        # test
        @test ri_refset(get_references_for_object(s.ep)) == s.expected
    end
    cms_block() do
        s = ri_create_setup()
        # test_update
        keep = get(objects(ReferenceIndex); base_content_type = JuangoCMS.refidx_base_ct(s.ep).id, content_type = ri_ct(s.ep).id,
                   content_path = "feed_image")
        remove = create(ReferenceIndex; base_content_type = JuangoCMS.refidx_base_ct(s.ep), content_type = ri_ct(s.ep),
                        object_id = string(s.ep.pk), to_content_type = ri_ct(Image), to_object_id = string(s.img1.pk),
                        model_path = "hero_image", content_path = "hero_image", content_path_hash = content_path_hash("hero_image"))
        create_or_update_for_object(s.ep)
        @test exists(filter(objects(ReferenceIndex); id = keep.id))
        @test !exists(filter(objects(ReferenceIndex); id = remove.id))
        @test ri_refset(get_references_for_object(s.ep)) == s.expected
    end
    cms_block() do
        s = ri_create_setup()
        # test_saving_base_model_does_not_remove_references
        ri_capture() do
            save!(get(objects(Page); pk = s.ep.pk))
        end
        @test ri_refset(get_references_for_object(s.ep)) == s.expected
    end
    cms_block() do
        s = ri_create_setup()
        # test_null_parental_key
        ri_capture() do
            save!(RI.ModelWithNullableParentalKey(; content = "<p><a linktype=\"page\" id=\"$(s.ep.id)\">event page</a></p>"))
        end
        # (models with a ParentalKey aren't indexable: their references are recorded against the parent, and there's none)
        @test count(get_references_to(s.ep)) == 0
        # test_lazy_parental_key (the parent isn't a lazy object here: Python's SimpleLazyObject)
        ri_capture() do
            save!(CT.EventPageRelatedLink(; page = s.ep, link_page = s.root, title = "Root"))
        end
        @test count(get_references_to(s.root)) == 1
    end
    cms_block() do
        s = ri_create_setup()
        # test_generic_foreign_key
        ri_capture() do
            add_child!(s.root, RI.GenericSnippetPage(; title = "generic snippet page", snippet_content_object = s.ep))
            add_child!(s.root, RI.GenericSnippetPage(; title = "generic snippet page", snippet_content_object = nothing))
        end
        @test count(get_references_to(s.ep)) == 1
    end
    cms_block() do
        s = ri_create_setup()
        # test_model_index_ignore_generic_foreign_key
        ri_capture() do
            add_child!(s.root, RI.GenericSnippetNoIndexPage(; title = "generic snippet page", snippet_content_object = s.ep))
            add_child!(s.root, RI.GenericSnippetNoIndexPage(; title = "generic snippet page", snippet_content_object = nothing))
        end
        @test count(get_references_to(s.ep)) == 0
    end
    cms_block() do
        s = ri_create_setup()
        # test_model_field_index_ignore_generic_foreign_key
        ct = ri_ct(s.ep)
        ri_capture() do
            add_child!(s.root, RI.GenericSnippetNoFieldIndexPage(; title = "generic snippet page", snippet_content_type_nonindexed = ct))
            add_child!(s.root, RI.GenericSnippetNoFieldIndexPage(; title = "generic snippet page", snippet_content_type_nonindexed = nothing))
        end
        @test count(get_references_to(ct)) == 0
    end
    cms_block() do
        s = ri_create_setup()
        # test_model_with_uuid_primary_key
        @test count(get_references_to(s.ep)) == 0
        ri_capture() do
            create(RI.AdvertWithCustomUUIDPrimaryKey; text = "An advertisement", page = s.ep)
        end
        @test count(get_references_to(s.ep)) == 1
    end
    cms_block() do
        s = ri_create_setup()
        # test_rebuild_references_index_no_verbosity
        out = IOBuffer()
        call_command("rebuild_references_index"; verbosity = 0, stdout = out)
        @test isempty(String(take!(out)))
    end
    cms_block() do
        s = ri_create_setup()
        # test_show_references_index
        out = IOBuffer()
        call_command("show_references_index"; stdout = out)
        o = String(take!(out))
        @test occursin("     3  JuangoCMS.Image", o)
        @test occursin("     4  $(parentmodule(CT.EventPage)).EventPage", o)
    end
    cms_block() do
        s = ri_create_setup()
        # test_inline_custom_pk_model (the parent is a HeadCountPage, not the event page: see RiTests)
        related = ri_event_page(; title = "Related page", slug = "related-page", date_from = Date(2025, 3, 21))
        ri_capture() do
            add_child!(s.root, related)
        end
        @test count(get_references_to(related)) == 0
        hc = ri_capture() do
            add_child!(s.root, RI.HeadCountPage(; title = "Head counts"))
        end
        ri_capture() do
            create(RI.HeadCountRelatedModelUsingPK; head_count = 1234, event_page = hc, related_page = related)
        end
        @test count(get_references_to(related)) == 1
    end
end

"TestDescribeOnDelete's setUp: an advert, a UUID advert, an image and a document, and the event page."
function ri_describe_setup()
    ri_rebuild()                                     # (setUpTestData)
    (; advert = create(CT.Advert; text = "An advertisement"), page = first(objects(CT.EventPage)),
       advert_uuid = create(RI.AdvertWithCustomUUIDPrimaryKey; text = "A UUID advertisement"),
       image = ri_image("My image"), document = ri_document("My document"))
end

@testset "TestDescribeOnDelete" begin
    cms_block() do
        s = ri_describe_setup()
        # test_describe_source_field_and_on_delete
        sf = stream_block(CT.VariousOnDeleteModel, :stream_field)
        page_link = "<p>Link to <a id=\"$(s.page.id)\" linktype=\"page\">a page</a></p>"
        cases = Any[
            # (references from ForeignKey)
            ((; text = "on_delete=CASCADE", on_delete_cascade = s.advert), s.advert, "On delete cascade", "the various on delete model will also be deleted"),
            ((; text = "on_delete=PROTECT", on_delete_protect = s.advert), s.advert, "On delete protect", "prevents deletion"),
            ((; text = "on_delete=RESTRICT", on_delete_restrict = s.advert), s.advert, "On delete restrict", "may prevent deletion"),
            ((; text = "on_delete=SET_NULL", on_delete_set_null = s.advert), s.advert, "On delete set null", "will unset the reference"),
            ((; text = "on_delete=SET_DEFAULT", on_delete_set_default = s.advert), s.advert, "On delete set default",
             "will be set to the default various on delete model"),
            ((; text = "on_delete=SET", on_delete_set = s.advert), s.advert, "On delete set", "will be set to a various on delete model specified by the system"),
            ((; text = "on_delete=DO_NOTHING", on_delete_do_nothing = s.advert), s.advert, "On delete do nothing", "will do nothing"),
            # (references from GenericForeignKey)
            ((; text = "GenericForeignKey", content_object = s.advert_uuid), s.advert_uuid, "Content object", "will unset the reference"),
            # (references from RichTextField)
            ((; text = "RichTextField model field", rich_text = page_link), s.page, "Rich text", "will unset the reference"),
            ((; text = "deep RichTextBlock", stream_field = [("advertisement_content", [("rich_text", RichText(page_link))])]), s.page,
             "Stream field → Advertisement content → Rich text", "will unset the reference"),
            # (references from StreamField)
            ((; text = "deep SnippetChooserBlock",
                stream_field = [("advertisement_content", [("captioned_advert", Dict("advert" => s.advert, "caption" => "Deep text"))])]),
             s.advert, "Stream field → Advertisement content → Captioned advert", "will unset the reference"),
            ((; text = "ImageChooserBlock", stream_field = [("image", s.image)]), s.image, "Stream field → Image", "will unset the reference"),
            ((; text = "DocumentChooserBlock", stream_field = [("document", s.document)]), s.document, "Stream field → Document",
             "will unset the reference"),
        ]
        for (kw, referred, field_description, on_delete_description) in cases
            # (None given for on_delete_set_default, so that it isn't the default advert but in the SET_DEFAULT case)
            haskey(kw, :on_delete_set_default) || (kw = merge(kw, (; on_delete_set_default = nothing)))
            obj = ri_capture() do
                create(CT.VariousOnDeleteModel; kw...)
            end
            usage = group_by_source_object(get_references_to(referred))
            referrer, references = usage[1]
            reference = references[1]
            @test (kw.text, usage.is_protected) == (kw.text, haskey(kw, :on_delete_protect))
            @test (kw.text, count(usage)) == (kw.text, 1)
            @test (kw.text, referrer) == (kw.text, obj)
            @test (kw.text, length(references)) == (kw.text, 1)
            @test (kw.text, describe_source_field(reference)) == (kw.text, field_description)
            @test (kw.text, describe_on_delete(reference)) == (kw.text, on_delete_description)
            Juango.delete!(obj)
        end
    end
    cms_block() do
        s = ri_describe_setup()
        # test_describe_source_field_and_on_delete_parental_key: the fixture's advert placements on the home page and the
        # Christmas page
        advert = first(order_by(objects(CT.Advert), "id"))
        usage = get_grouped_references_to(advert)
        @test count(usage) == 2
        for (_, references) in usage
            @test describe_source_field(references[1]) == "Advert placement → Advert"
            @test describe_on_delete(references[1]) == "the advert placement will also be deleted"
        end
        # test_describe_source_field_parental_key_with_lazy_verbose_name (a lazy verbose name, set for the test: Wagtail's
        # mock.patch)
        m = Juango.modelmeta(CT.AdvertPlacement)
        old = m.verbose_name
        m.verbose_name = gettext_lazy("lazy advert placement")
        try
            @test describe_source_field(get_grouped_references_to(advert)[1][2][1]) == "Lazy advert placement → Advert"
        finally
            m.verbose_name = old
        end
    end
    cms_block() do
        s = ri_describe_setup()
        # test_parental_key_with_related_query_name
        root = ri_home()
        speaker = CT.EventPageSpeaker(; first_name = "Willie", last_name = "Wagtail", link_page = root)
        ep = first(objects(CT.EventPage))
        Juango.add!(ep.speakers, speaker)
        ri_capture() do
            save!(ep)
        end
        refs = get_references_to(root)
        @test count(refs) == 1
        @test describe_source_field(first(refs)) == "Event page speaker → Link page"
        @test describe_on_delete(first(refs)) == "the event page speaker will also be deleted"
        # test_nonexistent_field: a field that isn't there (a stale reference, after the field was renamed)
        ref = create(ReferenceIndex; base_content_type = JuangoCMS.refidx_base_ct(s.advert), content_type = ri_ct(s.advert),
                     object_id = string(s.advert.pk), to_content_type = ri_ct(s.page), to_object_id = string(s.page.pk),
                     model_path = "nonexistent_field", content_path = "some_path", content_path_hash = content_path_hash("some_path"))
        @test_throws Juango.FieldDoesNotExist describe_source_field(ref)
    end
    cms_block() do
        s = ri_describe_setup()
        # test_foreign_key_in_nested_child_model
        root = ri_home()
        speaker = CT.EventPageSpeaker(; first_name = "Willie", last_name = "Wagtail", link_page = root)
        ep = first(objects(CT.EventPage))
        Juango.add!(ep.speakers, speaker)
        Juango.add!(speaker.awards, CT.EventPageSpeakerAward(; name = "Best Speaker", certificate = s.document))
        ri_capture() do
            save!(ep)
        end
        refs = get_references_to(s.document)
        @test count(refs) == 1
        @test describe_source_field(first(refs)) == "Event page speaker → Event page speaker award → Certificate"
        @test describe_on_delete(first(refs)) == "will unset the reference"
    end
end

"TestBulkFetch's setUpTestData: three images, two documents and an event page using some of them."
function ri_bulk_setup()
    i1, i2, i3 = ri_image("Test image 1"), ri_image("Test image 2"), ri_image("Test image 3")
    d1, d2 = ri_document("Test document 1"), ri_document("Test document 2")
    ep = ri_event_page(; title = "Event page", slug = "event-page", date_from = Date(2001, 1, 1), feed_image = i1)
    ep.carousel_items = [CT.EventPageCarouselItem(; caption = "hello image 1", image = i1, sort_order = 1),
                         CT.EventPageCarouselItem(; caption = "hi image 2", image = i2, sort_order = 2),
                         CT.EventPageCarouselItem(; caption = "it's image 1 again", image = i1, sort_order = 3),
                         CT.EventPageCarouselItem(; caption = "now a doc", link_document = d2, sort_order = 4)]
    ri_capture() do
        add_child!(ri_home(), ep)
        save!(ep)
    end
    items = collect(order_by(ep.carousel_items, "sort_order"))
    (; i1, i2, i3, d1, d2, ep, items)
end
ri_simplified(refs) = Set((Int(r.to_content_type_id), string(r.to_object_id), Int(r.base_content_type_id), string(r.object_id), string(r.content_path))
                          for r in refs)
ri_grouped(refs) = Dict(item => [(g[1], Set(string(r.content_path) for r in g[2])) for g in groups] for (item, groups) in refs)

@testset "TestBulkFetch" begin
    cms_block() do
        s = ri_bulk_setup()
        page_ct, image_ct, doc_ct = ri_ct(Page).id, ri_ct(Image).id, ri_ct(Document).id
        pid = string(s.ep.pk)
        base_page = get(objects(Page); pk = s.ep.pk)
        # test_get_references_to_in_bulk_with_empty_queryset_or_list
        n = nq() do
            refs = get_references_to_in_bulk(Juango.none(objects(Image)))
            @test refs isa QuerySet && length(collect(refs)) == 0
        end
        @test n == 0
        n = nq() do
            refs = get_references_to_in_bulk([])
            @test refs isa QuerySet && length(collect(refs)) == 0
        end
        @test n == 0
        # test_get_references_to_in_bulk_with_queryset
        local refs
        n = nq() do
            refs = collect(get_references_to_in_bulk(filter(objects(Image); pk__in = [s.i1.pk, s.i2.pk, s.i3.pk])))
            @test length(refs) == 4
        end
        @test n == 1
        @test ri_simplified(refs) == Set([(image_ct, string(s.i1.pk), page_ct, pid, "carousel_items.$(s.items[1].pk).image"),
                                          (image_ct, string(s.i1.pk), page_ct, pid, "carousel_items.$(s.items[3].pk).image"),
                                          (image_ct, string(s.i1.pk), page_ct, pid, "feed_image"),
                                          (image_ct, string(s.i2.pk), page_ct, pid, "carousel_items.$(s.items[2].pk).image")])
        # test_get_references_to_in_bulk_with_list_of_mixed_instances
        n = nq() do
            refs = collect(get_references_to_in_bulk([s.i1, s.i2, s.d1, s.d2]))
            @test length(refs) == 5
        end
        @test n == 1
        @test ri_simplified(refs) == Set([(image_ct, string(s.i1.pk), page_ct, pid, "carousel_items.$(s.items[1].pk).image"),
                                          (image_ct, string(s.i1.pk), page_ct, pid, "carousel_items.$(s.items[3].pk).image"),
                                          (image_ct, string(s.i1.pk), page_ct, pid, "feed_image"),
                                          (image_ct, string(s.i2.pk), page_ct, pid, "carousel_items.$(s.items[2].pk).image"),
                                          (doc_ct, string(s.d2.pk), page_ct, pid, "carousel_items.$(s.items[4].pk).link_document")])
        # test_get_grouped_references_to_in_bulk_with_empty_queryset_or_list
        n = nq() do
            g = get_grouped_references_to_in_bulk(Juango.none(objects(Image)))
            @test g isa AbstractDict && isempty(g)
        end
        @test n == 0
        n = nq() do
            g = get_grouped_references_to_in_bulk([])
            @test g isa AbstractDict && isempty(g)
        end
        @test n == 0
        # test_get_grouped_references_to_in_bulk_with_queryset: one query for the references, one for the images
        local g
        n = nq() do
            g = get_grouped_references_to_in_bulk(filter(objects(Image); pk__in = [s.i1.pk, s.i2.pk, s.i3.pk]))
            @test length(g) == 3
        end
        @test n == 2
        @test ri_grouped(g) == Dict(s.i1 => [(base_page, Set(["carousel_items.$(s.items[1].pk).image", "carousel_items.$(s.items[3].pk).image",
                                                                 "feed_image"]))],
                                    s.i2 => [(base_page, Set(["carousel_items.$(s.items[2].pk).image"]))],
                                    s.i3 => [])
        # test_get_grouped_references_to_in_bulk_with_list_of_mixed_instances: one query (the objects are in memory)
        n = nq() do
            g = get_grouped_references_to_in_bulk([s.i1, s.i2, s.d1, s.d2])
            @test length(g) == 4
        end
        @test n == 1
        @test ri_grouped(g) == Dict(s.i1 => [(base_page, Set(["carousel_items.$(s.items[1].pk).image", "carousel_items.$(s.items[3].pk).image",
                                                                 "feed_image"]))],
                                    s.i2 => [(base_page, Set(["carousel_items.$(s.items[2].pk).image"]))],
                                    s.d1 => [],
                                    s.d2 => [(base_page, Set(["carousel_items.$(s.items[4].pk).link_document"]))])
    end
end

@testset "TestReferenceIndex" begin
    cms_block() do
        # test_target_deletion_leaves_orphan (#13632 in Wagtail): deleting the target removes the references to it
        root = ri_home()
        target = add_child!(root, Page(; title = "Target2", slug = "target2"))
        source = add_child!(root, Page(; title = "Source2", slug = "source2"))
        create(ReferenceIndex; base_content_type = JuangoCMS.refidx_base_ct(source), content_type = ri_ct(source), object_id = string(source.pk),
               to_content_type = JuangoCMS.refidx_base_ct(target), to_object_id = string(target.pk), model_path = "body",
               content_path = "body.0.value", content_path_hash = content_path_hash("body.0.value"))
        @test count(get_references_to(target)) == 1
        tid = target.pk
        delete_page!(target)
        @test count(filter(objects(ReferenceIndex); to_object_id = string(tid), to_content_type = JuangoCMS.refidx_base_ct(Page).id)) == 0
    end
end

# --- wagtail/snippets/tests/test_usage.py -------------------------------------------------------------------------------

ri_html(r) = String(copy(r.body))

@testset "snippets test_usage: TestUsageCount, TestUsedBy" begin
    sn_block(; fixture = true) do
        ri_rebuild()
        advert = get(objects(CT.Advert); pk = 1)
        # test_snippet_usage_count
        @test count(get_grouped_references_to(advert)) == 2
        # test_snippet_used_by
        usage = get_grouped_references_to(advert)
        @test usage[1] isa Tuple && usage[1][1] isa Page && usage[1][2] isa Vector && usage[1][2][1] isa ReferenceIndex
    end
end

@testset "snippets test_usage: TestSnippetUsageView" begin
    sn_block(; fixture = true) do
        c, u = sn_login()
        # test_use_latest_draft_as_title
        snippet = create(ST.DraftStateModel; text = "Draft-enabled Foo, Published")
        publish!(save_revision!(snippet))
        snippet.text = "Draft-enabled Bar, In Draft"
        save_revision!(snippet)
        r = get(c, sn_url(ST.DraftStateModel, "usage", snippet))
        @test r.status == 200
        @test occursin("<span class=\"w-breadcrumbs__sublabel\">Draft-enabled Bar, In Draft</span>", ri_html(r))
        # test_usage_with_describe_on_delete_set_null
        page = first(objects(CT.EventPage))
        ri_capture(() -> save!(page))
        @test count(get_grouped_references_to(page.feed_image)) == 1
        r = get(c, reverse_url("cmsadmin:images_usage"; image_id = page.feed_image_id) * "?describe_on_delete=1")
        @test occursin(page.title, ri_html(r)) && occursin("<td>Event page</td>", ri_html(r))
        @test !occursin("<th>Field</th>", ri_html(r)) && occursin("<th>If you confirm deletion</th>", ri_html(r))
        @test occursin("Feed image", ri_html(r)) && occursin(": will unset the reference", ri_html(r))
    end
    sn_block(; fixture = true) do
        c, u = sn_login()
        # test_usage
        gfk_page = ri_capture() do
            page = get(objects(Page); pk = 2)
            save!(page)
            add_child!(page, RI.GenericSnippetPage(; title = "Foobar Title", snippet_content_object = get(objects(CT.Advert); pk = 1)))
        end
        r = get(c, sn_rev("wagtailsnippets_tests_advert:usage"; pk = "1"))
        h = ri_html(r)
        @test occursin("Welcome to the Wagtail test site!", h) && occursin("Foobar Title", h)
        @test occursin("<td>Generic snippet page</td>", h) && occursin("Snippet content object", h)
        @test occursin("<th>Field</th>", h) && !occursin("<th>If you confirm deletion</th>", h)
        @test occursin(reverse_url("cmsadmin:edit"; page_id = gfk_page.id) * "#:w:contentpath=snippet_content_object", h)
        # test_usage_with_describe_on_delete_cascade
        h = ri_html(get(c, sn_rev("wagtailsnippets_tests_advert:usage"; pk = "1") * "?describe_on_delete=1"))
        @test occursin("Welcome to the Wagtail test site!", h) && occursin("<td>Page</td>", h)
        @test !occursin("<th>Field</th>", h) && occursin("<th>If you confirm deletion</th>", h)
        @test occursin("Advert", h) && occursin(": the advert placement will also be deleted", h)
        # test_usage_without_edit_permission_on_page
        u2 = cms_user("cmstest-other")
        Juango.add!(u2.user_permissions, sn_perm("access_admin"))
        Juango.add!(u2.user_permissions, sn_perm(CT.Advert, "change_advert"))
        c2 = Client(); force_login!(c2, u2)
        r = get(c2, sn_rev("wagtailsnippets_tests_advert:usage"; pk = "1"))
        h = ri_html(r)
        @test r.status == 200
        @test !occursin("Welcome to the Wagtail test site!", h) && occursin("(Private page)", h) && occursin("<td>Page</td>", h)
        @test occursin("<th>Field</th>", h) && !occursin("<th>If you confirm deletion</th>", h)
        @test occursin("<li>Advert placement → Advert</li>", h)
        # test_usage_without_edit_permission_on_snippet
        Juango.remove!(u2.user_permissions, sn_perm(CT.Advert, "change_advert"))
        r = get(c2, sn_rev("wagtailsnippets_tests_advert:usage"; pk = "1"))
        @test sn_redirects(r, sn_rev("home"))
    end
    sn_block(; fixture = true) do
        c, u = sn_login()
        # test_usage_with_describe_on_delete_gfk
        advert = get(objects(CT.Advert); pk = 1)
        ri_capture(() -> add_child!(get(objects(Page); pk = 1), RI.GenericSnippetPage(; title = "Foobar Title", snippet_content_object = advert)))
        @test count(get_grouped_references_to(advert)) == 1
        h = ri_html(get(c, sn_rev("wagtailsnippets_tests_advert:usage"; pk = "1") * "?describe_on_delete=1"))
        @test !occursin("Welcome to the Wagtail test site!", h) && occursin("Foobar Title", h)
        @test occursin("<td>Generic snippet page</td>", h)
        @test !occursin("<th>Field</th>", h) && occursin("<th>If you confirm deletion</th>", h)
        @test occursin("Snippet content object", h) && occursin(": will unset the reference", h)
    end
end

# --- wagtail/admin/tests/pages/test_page_usage.py -----------------------------------------------------------------------

@testset "test_page_usage: TestPageUsage" begin
    fp_block(; fixture = false) do
        c = Client(); cms_login(c)
        root_page = get(objects(Page); depth = 2)
        page = ri_capture(() -> add_child!(root_page, CT.SimplePage(; title = "Hello world!", slug = "hello-world", content = "hello")))
        usage_url = reverse_url("cmsadmin:usage"; page_id = page.id)
        edit_url = reverse_url("cmsadmin:edit"; page_id = page.id)
        # test_simple
        r = get(c, usage_url)
        @test r.status == 200 && occursin("Usage", ri_html(r)) && occursin("Hello world!", ri_html(r))
        bs = r.context["breadcrumbs"]
        @test [b["title"] for b in bs][2:end] == [JuangoCMS.admin_display_title(root_page), "Hello world! (simple page)", "Usage"]
        @test bs[end]["url"] == "" && bs[end]["sublabel"] == "Hello world! (simple page)"
        @test count("href=\"$edit_url\"", ri_html(r)) == 1
        @test occursin(Regex("<a class=\"[^\"]*\\bbutton\\b[^\"]*\\bw-header-button\\b[^\"]*\" href=\"$edit_url\""), ri_html(r))
        # test_has_private_usage
        ri_capture(() -> create(RI.PageChooserModel; page = page))
        h = ri_html(get(c, usage_url))
        @test occursin("(Private page chooser model)", h) && occursin("<td>Page chooser model</td>", h)
        # test_has_editable_usage
        form_page = ri_capture(() -> add_child!(root_page, FP.FormPageWithRedirect(; title = "Contact us", slug = "contact-us",
            to_address = "to@email.com", from_address = "from@email.com", subject = "The subject", thank_you_redirect_page = page)))
        h = ri_html(get(c, usage_url))
        @test occursin("Contact us", h)
        @test occursin(reverse_url("cmsadmin:edit"; page_id = form_page.id) * "#:w:contentpath=thank_you_redirect_page", h)
        @test occursin("Thank you redirect page", h) && occursin("<td>Form page with redirect</td>", h)
        # test_pagination
        ri_capture(() -> foreach(_ -> create(RI.PageChooserModel; page = page), 1:50))
        h = ri_html(get(c, usage_url * "?p=2"))
        @test occursin("Page 2 of 3", h)
        @test all(n -> occursin("$usage_url?p=$n", h), 1:3)
    end
end
