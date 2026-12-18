# The v3 images and documents endpoints (src/api/media_v3.jl): Wagtail's tests from wagtail/images/tests/test_api_v3 and
# wagtail/documents/tests/test_api_v3 (test_listing, test_detail, test_create, test_update, test_delete, test_schemas).
# Left out: the frontend cache purges (those
# are the models' signals, tested in cms_frontend_cache.jl), the custom image and document models (the tests run with the
# default ones) and the stored-file-on-commit test. Helpers are named v3_media_.
# julia --project=test lib/JuangoCMS/test/cms_api_v3_media.jl   (from Juango's root; see test/setup.jl)
@isdefined(V3_SETUP_DONE) || include(joinpath(@__DIR__, "cms_api_v3_setup.jl"))

"A media block: no fixture (Wagtail's TestV3Base), but the root collection."
v3_media_block(f) = sx_v3_block() do
    first(filter(objects(Collection); depth = 1)) === nothing && Juango.add_root!(Collection; name = "Root")
    f()
end
v3_media_png_bytes(; size = (640, 480)) = JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(size[1], size[2], (255, 255, 255, 255)))
v3_media_png() = UploadedFile("test.png", v3_media_png_bytes(); content_type = "image/png")
v3_media_image(; title = "Test image", kw...) = create(Image; title = title, file = v3_media_png(), kw...)
v3_media_doc(; title = "Test document", kw...) =
    create(Document; title = title, file = UploadedFile("test.txt", Vector{UInt8}("Test document contents"); content_type = "text/plain"), kw...)
v3_media_root() = get(objects(Collection); depth = 1)
v3_media_collection(name; parent = v3_media_root()) = add_child!(parent; name = name)
v3_media_ids(r) = [x["id"] for x in sx_v3_json(r)["items"]]
v3_media_perm(T, code) = get(objects(Juango.Permission); content_type = get_for_model(T), codename = code)
"A user in a new group with `code` on each collection (Wagtail's `grant_collection_permission`)."
function v3_media_grant!(user, T, code, collections...; group = "group-$(Juango.get_username(user))-$code")
    g = first(filter(objects(Juango.Group); name = group))
    g === nothing && (g = create(Juango.Group; name = group))
    Juango.add!(user.groups, g)
    for c in collections
        create(GroupCollectionPermission; group = g, collection = c, permission = v3_media_perm(T, code))
    end
    user
end
v3_media_list(c, name; kw...) = get(c, sx_v3_url("list_$(name)s") * (isempty(kw) ? "" : "?" * Juango.urlencode([string(k) => string(v) for (k, v) in kw])))
v3_media_create(c, name, data) = post(c, sx_v3_url("create_$name"), data)
v3_media_patch(c, name, id, data) = sx_v3_patch(c, sx_v3_url("update_$name"; Symbol("$(name)_id") => string(id)), data)
v3_media_delete(c, name, id) = Juango.body_request(c, "DELETE", sx_v3_url("delete_$name"; Symbol("$(name)_id") => string(id)), "")
v3_media_detail(c, name, id) = get(c, sx_v3_url("detail_$name"; Symbol("$(name)_id") => string(id)))
v3_media_logs(o) = String[e.action for e in order_by(filter(objects(ModelLogEntry); content_type_id = get_for_model(typeof(o)).id,
                                                            object_id = string(o.id)), "timestamp", "id")]

@testset "v3 images and documents API" begin

@testset "TestV3ImageListing" begin
    v3_media_block() do
        c = Client()
        # test_anonymous_can_list
        r = v3_media_list(c, "image")
        @test r.status == 200
        d = sx_v3_json(r)
        @test haskey(d, "count") && haskey(d, "items") && d["count"] == 0
        # test_listing_excludes_restricted_collection
        restricted = v3_media_collection("Secret")
        image = v3_media_image(; collection_id = restricted.id)
        create(CollectionViewRestriction; collection_id = restricted.id, restriction_type = "login")
        r = v3_media_list(c, "image")
        @test sx_v3_json(r)["count"] == 0 && !(image.id in v3_media_ids(r))
        # test_listing_excludes_restricted_collection_descendant
        child = v3_media_collection("Child"; parent = restricted)
        image2 = v3_media_image(; collection_id = child.id)
        @test !(image2.id in v3_media_ids(v3_media_list(c, "image")))
        # test_meta_fields
        v3_media_image()
        item = sx_v3_json(v3_media_list(c, "image"))["items"][1]
        @test Set(keys(item["meta"])) == Set(["type", "detail_url", "tags", "download_url"])
        @test item["meta"]["type"] == "cms.Image"
        # test_search_by_title
        v3_media_image(; title = "Wagtail bird"); v3_media_image(; title = "Bakery bun")
        d = sx_v3_json(v3_media_list(c, "image"; search = "Wagtail"))
        @test d["count"] == 1 && d["items"][1]["title"] == "Wagtail bird"
        # test_order_by_title
        titles = [x["title"] for x in sx_v3_json(v3_media_list(c, "image"; order = "title"))["items"]]
        @test titles == sort(titles) && first(titles) == "Bakery bun"
        # test_filter_by_title
        @test sx_v3_json(v3_media_list(c, "image"; title = "Bakery bun"))["count"] == 1
        # test_listing_prefetches_tags (one tags query for the whole page, not one per image)
        for i in 0:2
            add_tags!(v3_media_image(; title = "Image $i"), "one", "two")
        end
        @test sx_v3_tag_queries(() -> v3_media_list(c, "image")) == 1
        @test all(x -> startswith(x["title"], "Image ") ? x["meta"]["tags"] == ["one", "two"] : true,
                  sx_v3_json(v3_media_list(c, "image"))["items"])
    end
end

@testset "TestV3ImageDetail" begin
    v3_media_block() do
        c = Client()
        # test_anonymous_can_get_detail
        image = v3_media_image()
        r = v3_media_detail(c, "image", image.id)
        @test r.status == 200
        d = sx_v3_json(r)
        @test d["id"] == image.id && d["title"] == "Test image" && d["width"] == 640 && d["height"] == 480
        @test d["meta"]["type"] == "cms.Image" && d["meta"]["download_url"] !== nothing
        # test_detail_excludes_restricted_collection
        restricted = v3_media_collection("Secret")
        hidden = v3_media_image(; collection_id = restricted.id)
        create(CollectionViewRestriction; collection_id = restricted.id, restriction_type = "login")
        @test v3_media_detail(c, "image", hidden.id).status == 404
        # test_detail_excludes_restricted_collection_descendant
        child = v3_media_collection("Child"; parent = restricted)
        @test v3_media_detail(c, "image", v3_media_image(; collection_id = child.id).id).status == 404
        # test_unknown_id_returns_404
        @test v3_media_detail(c, "image", 999999).status == 404
    end
end

@testset "TestV3ImageCreate" begin
    v3_media_block() do
        # test_anonymous_returns_401
        sx_v3_problem(v3_media_create(Client(), "image", Dict("file" => v3_media_png(), "title" => "Test")); status = 401)
        # test_superuser_can_create
        c, user = sx_v3_superclient()
        r = v3_media_create(c, "image", Dict("file" => v3_media_png(), "title" => "New image"))
        r.status == 201 || println(text(r))
        @test r.status == 201
        d = sx_v3_json(r)
        @test d["title"] == "New image" && d["width"] == 640 && d["height"] == 480
        image = get(objects(Image); id = d["id"])
        @test image.uploaded_by_user_id == user.id && image.file_size !== nothing && !isempty(something(image.file_hash, ""))
        # test_audit_log
        @test v3_media_logs(image) == ["wagtail.create"]
        # test_missing_title_returns_422
        sx_v3_problem(v3_media_create(c, "image", Dict("file" => v3_media_png())); status = 422)
        # test_missing_file_returns_422
        sx_v3_problem(v3_media_create(c, "image", Dict("title" => "No file")); status = 422)
        # test_bad_extension_returns_422
        sx_v3_problem(v3_media_create(c, "image", Dict("file" => UploadedFile("not-an-image.txt", Vector{UInt8}("hello"); content_type = "text/plain"),
                                                       "title" => "Test")); status = 422, errors = [Dict("loc" => ["file"])])
        # test_corrupt_file_returns_422
        sx_v3_problem(v3_media_create(c, "image", Dict("file" => UploadedFile("bad.png", Vector{UInt8}("not really a png"); content_type = "image/png"),
                                                       "title" => "Test")); status = 422, errors = [Dict("loc" => ["file"])])
        # test_oversized_file_returns_422
        override_settings(; WAGTAILIMAGES_MAX_UPLOAD_SIZE = 10) do
            sx_v3_problem(v3_media_create(c, "image", Dict("file" => v3_media_png(), "title" => "Test")); status = 422, errors = [Dict("loc" => ["file"])])
        end
        # test_too_many_pixels_returns_422
        override_settings(; WAGTAILIMAGES_MAX_IMAGE_PIXELS = 1000) do
            sx_v3_problem(v3_media_create(c, "image", Dict("file" => v3_media_png(), "title" => "Test")); status = 422, errors = [Dict("loc" => ["file"])])
        end
        # test_user_without_add_permission_gets_403
        sx_v3_problem(v3_media_create(sx_v3_client(cms_user("noperms")), "image", Dict("file" => v3_media_png(), "title" => "Test"));
                      status = 403, detail_contains = "Permission denied")
        # test_user_with_add_permission_in_one_collection_gets_default_collection
        only_ = v3_media_collection("Only")
        adder = v3_media_grant!(cms_user("adder"), Image, "add_image", only_)
        r = v3_media_create(sx_v3_client(adder), "image", Dict("file" => v3_media_png(), "title" => "Test"))
        @test r.status == 201 && get(objects(Image); id = sx_v3_json(r)["id"]).collection_id == only_.id
        # test_forbidden_collection_returns_422
        allowed, also, forbidden = v3_media_collection("Allowed"), v3_media_collection("Also allowed"), v3_media_collection("Forbidden")
        adder2 = v3_media_grant!(cms_user("adder2"), Image, "add_image", allowed, also)
        sx_v3_problem(v3_media_create(sx_v3_client(adder2), "image", Dict("file" => v3_media_png(), "title" => "Test", "collection_id" => string(forbidden.id)));
                      status = 422, errors = [Dict("loc" => ["collection"])])
        # test_missing_collection_with_multiple_permitted_collections_returns_422
        sx_v3_problem(v3_media_create(sx_v3_client(adder2), "image", Dict("file" => v3_media_png(), "title" => "Test"));
                      status = 422, errors = [Dict("loc" => ["collection"])])
    end
end

@testset "TestV3ImageUpdate" begin
    v3_media_block() do
        image = v3_media_image(; title = "Original")
        # test_anonymous_returns_401
        sx_v3_problem(v3_media_patch(Client(), "image", image.id, Dict("title" => "Changed")); status = 401)
        c, _ = sx_v3_superclient()
        # test_superuser_can_update_title
        r = v3_media_patch(c, "image", image.id, Dict("title" => "Changed"))
        r.status == 200 || println(text(r))
        @test r.status == 200 && sx_v3_json(r)["title"] == "Changed"
        @test get(objects(Image); id = image.id).title == "Changed"
        # test_audit_log
        @test "wagtail.edit" in v3_media_logs(image)
        # test_partial_update_leaves_other_fields_untouched
        image.description = "Keep me"; save!(image; update_fields = [:description])
        @test v3_media_patch(c, "image", image.id, Dict("title" => "Changed again")).status == 200
        @test get(objects(Image); id = image.id).description == "Keep me"
        # test_update_focal_point
        @test v3_media_patch(c, "image", image.id, Dict("focal_point_x" => 100, "focal_point_y" => 200)).status == 200
        i2 = get(objects(Image); id = image.id)
        @test i2.focal_point_x == 100 && i2.focal_point_y == 200
        # test_update_collection_to_permitted_collection
        old = image.collection; new = v3_media_collection("New home")
        editor = cms_user("editor")
        v3_media_grant!(editor, Image, "change_image", get(objects(Collection); id = old.id); group = "image editors")
        v3_media_grant!(editor, Image, "add_image", new; group = "image editors")
        r = v3_media_patch(sx_v3_client(editor), "image", image.id, Dict("collection_id" => new.id))
        r.status == 200 || println(text(r))
        @test r.status == 200 && get(objects(Image); id = image.id).collection_id == new.id
        # test_update_to_forbidden_collection_returns_422
        image3 = v3_media_image(; title = "Third")
        editor2 = cms_user("editor2")
        allowed, also, forbidden = v3_media_collection("Allowed"), v3_media_collection("Also allowed"), v3_media_collection("Forbidden")
        v3_media_grant!(editor2, Image, "change_image", v3_media_root(); group = "collection editors")
        v3_media_grant!(editor2, Image, "add_image", allowed, also; group = "collection editors")
        sx_v3_problem(v3_media_patch(sx_v3_client(editor2), "image", image3.id, Dict("collection_id" => forbidden.id)); status = 422,
                      errors = [Dict("loc" => ["collection"])])
        # test_uploader_with_add_permission_can_edit_own_image
        uploader = v3_media_grant!(cms_user("uploader"), Image, "add_image", v3_media_root(); group = "uploaders")
        mine = v3_media_image(; title = "Mine", uploaded_by_user_id = uploader.id)
        @test v3_media_patch(sx_v3_client(uploader), "image", mine.id, Dict("title" => "Mine now")).status == 200
        # test_cannot_edit_other_users_image_without_change_permission
        owner = cms_user("owner")
        theirs = v3_media_image(; title = "Theirs", uploaded_by_user_id = owner.id)
        other = v3_media_grant!(cms_user("other"), Image, "add_image", v3_media_root(); group = "others")
        sx_v3_problem(v3_media_patch(sx_v3_client(other), "image", theirs.id, Dict("title" => "Theirs")); status = 403,
                      detail_contains = "You do not have permission to perform the 'edit' action on this object.")
    end
end

@testset "TestV3ImageDelete" begin
    v3_media_block() do
        image = v3_media_image()
        # test_anonymous_returns_401
        sx_v3_problem(v3_media_delete(Client(), "image", image.id); status = 401)
        c, _ = sx_v3_superclient()
        # test_superuser_can_delete, test_audit_log
        doomed = v3_media_image(; title = "Doomed")
        @test v3_media_delete(c, "image", doomed.id).status == 204
        @test first(filter(objects(Image); id = doomed.id)) === nothing
        @test v3_media_logs(doomed) == ["wagtail.delete"]
        # test_user_without_delete_permission_gets_403
        noperms = v3_media_grant!(cms_user("noperms"), Image, "add_image", v3_media_root(); group = "noperms")
        sx_v3_problem(v3_media_delete(sx_v3_client(noperms), "image", image.id); status = 403,
                      detail_contains = "You do not have permission to perform the 'delete' action on this object.")
        # test_uploader_with_add_permission_can_delete_own_image
        uploader = v3_media_grant!(cms_user("uploader"), Image, "add_image", v3_media_root(); group = "uploaders")
        mine = v3_media_image(; uploaded_by_user_id = uploader.id)
        @test v3_media_delete(sx_v3_client(uploader), "image", mine.id).status == 204
        # test_unknown_id_returns_404
        @test v3_media_delete(c, "image", 999999).status == 404
    end
end

@testset "TestV3ImageSchemas" begin
    v3_media_block() do
        schemas = sx_v3_json(get(Client(), sx_v3_url("openapi-json")))["components"]["schemas"]
        # test_read_schema_shape
        @test Set(["id", "title", "width", "height", "meta"]) ⊆ Set(keys(schemas["ImageSchema"]["properties"]))
        # test_create_schema_fields
        cs = schemas["ImageCreateSchema"]
        @test haskey(cs["properties"], "file") && haskey(cs["properties"], "title") && "file" in cs["required"]
        # test_patch_schema_fields_are_optional
        @test !haskey(schemas["ImagePatchSchema"], "required") && haskey(schemas["ImagePatchSchema"]["properties"], "title")
        @test !haskey(schemas["ImagePatchSchema"]["properties"], "file")
    end
end

@testset "TestV3DocumentListing" begin
    v3_media_block() do
        c = Client()
        # test_anonymous_can_list
        document = v3_media_doc()
        r = v3_media_list(c, "document")
        @test r.status == 200 && sx_v3_json(r)["count"] == 1 && v3_media_ids(r) == [document.id]
        # test_meta_fields_and_absolute_urls
        item = sx_v3_json(r)["items"][1]
        @test Set(keys(item["meta"])) == Set(["type", "detail_url", "tags", "download_url"])
        @test item["meta"]["type"] == "cms.Document"
        @test endswith(item["meta"]["detail_url"], sx_v3_url("detail_document"; document_id = string(item["id"])))
        @test occursin("/documents/$(item["id"])/", item["meta"]["download_url"])
        # (absolute, as Wagtail's get_full_url: the API's base URL, else the request's)
        @test startswith(item["meta"]["download_url"], "http://")
        override_settings(; WAGTAILAPI_BASE_URL = "https://api.example.com") do
            u = sx_v3_json(v3_media_list(c, "document"))["items"][1]["meta"]["download_url"]
            @test startswith(u, "https://api.example.com/documents/$(item["id"])/")
            @test sx_v3_json(v3_media_detail(c, "document", item["id"]))["meta"]["download_url"] == u
        end
        # test_listing_prefetches_tags
        for i in 0:2
            add_tags!(v3_media_doc(; title = "Document $i"), "one", "two")
        end
        @test sx_v3_tag_queries(() -> v3_media_list(c, "document")) == 1
        delete!(filter(objects(Document); title__startswith = "Document "))
        # test_search_by_title
        v3_media_doc(; title = "Wagtail guide"); v3_media_doc(; title = "Django guide")
        d = sx_v3_json(v3_media_list(c, "document"; search = "Wagtail"))
        @test d["count"] == 1 && d["items"][1]["title"] == "Wagtail guide"
        # test_order_by_title
        titles = [x["title"] for x in sx_v3_json(v3_media_list(c, "document"; order = "title"))["items"]]
        @test titles == sort(titles)
        # test_filter_by_title
        only_ = v3_media_doc(; title = "Only this")
        @test v3_media_ids(v3_media_list(c, "document"; title = "Only this")) == [only_.id]
        # test_direct_login_restriction_excludes_anonymous, test_direct_login_restriction_accepts_bearer_user
        login_only = v3_media_collection("Login only")
        doc = v3_media_doc(; collection_id = login_only.id)
        create(CollectionViewRestriction; collection_id = login_only.id, restriction_type = "login")
        @test !(doc.id in v3_media_ids(v3_media_list(c, "document")))
        sc, _ = sx_v3_superclient()
        @test doc.id in v3_media_ids(v3_media_list(sc, "document"))
        # test_direct_group_restriction_checks_bearer_user_groups
        group_only = v3_media_collection("Group only")
        gdoc = v3_media_doc(; collection_id = group_only.id)
        allowed = create(Juango.Group; name = "allowed document readers")
        restriction = create(CollectionViewRestriction; collection_id = group_only.id, restriction_type = "groups")
        Juango.add!(restriction.groups, allowed)
        @test !(gdoc.id in v3_media_ids(v3_media_list(sx_v3_client(cms_user("outsider")), "document")))
        member = cms_user("member"); Juango.add!(member.groups, allowed)
        @test gdoc.id in v3_media_ids(v3_media_list(sx_v3_client(member), "document"))
        # test_ancestor_restriction_hides_descendant_document
        parent = v3_media_collection("Restricted parent")
        child = v3_media_collection("Child"; parent = parent)
        cdoc = v3_media_doc(; collection_id = child.id)
        create(CollectionViewRestriction; collection_id = parent.id, restriction_type = "login")
        @test !(cdoc.id in v3_media_ids(v3_media_list(c, "document")))
    end
end

@testset "TestV3DocumentDetail" begin
    v3_media_block() do
        c = Client()
        # test_anonymous_can_get_detail
        document = v3_media_doc()
        r = v3_media_detail(c, "document", document.id)
        @test r.status == 200 && sx_v3_json(r)["id"] == document.id && sx_v3_json(r)["title"] == "Test document"
        # test_direct_restriction_returns_404
        restricted = v3_media_collection("Secret")
        hidden = v3_media_doc(; collection_id = restricted.id)
        create(CollectionViewRestriction; collection_id = restricted.id, restriction_type = "login")
        @test v3_media_detail(c, "document", hidden.id).status == 404
        # test_ancestor_restriction_returns_404
        child = v3_media_collection("Child"; parent = restricted)
        @test v3_media_detail(c, "document", v3_media_doc(; collection_id = child.id).id).status == 404
        # test_unknown_id_returns_404
        @test v3_media_detail(c, "document", 999999).status == 404
    end
end

@testset "TestV3DocumentCreate" begin
    v3_media_block() do
        upload() = UploadedFile("test.txt", Vector{UInt8}("Test document contents"); content_type = "text/plain")
        # test_anonymous_returns_401
        sx_v3_problem(v3_media_create(Client(), "document", Dict("file" => upload(), "title" => "Test")); status = 401)
        # test_superuser_can_create
        c, user = sx_v3_superclient()
        r = v3_media_create(c, "document", Dict("file" => upload(), "title" => "New document"))
        r.status == 201 || println(text(r))
        @test r.status == 201
        doc = get(objects(Document); id = sx_v3_json(r)["id"])
        @test doc.title == "New document" && doc.uploaded_by_user_id == user.id
        @test v3_media_logs(doc) == ["wagtail.create"]
        # test_missing_title_returns_422, test_missing_file_returns_422
        sx_v3_problem(v3_media_create(c, "document", Dict("file" => upload())); status = 422)
        sx_v3_problem(v3_media_create(c, "document", Dict("title" => "No file")); status = 422)
        # test_user_without_add_permission_gets_403
        sx_v3_problem(v3_media_create(sx_v3_client(cms_user("noperms")), "document", Dict("file" => upload(), "title" => "Test")); status = 403)
        # test_single_permitted_collection_is_selected
        only_ = v3_media_collection("Only")
        adder = v3_media_grant!(cms_user("adder"), Document, "add_document", only_)
        r = v3_media_create(sx_v3_client(adder), "document", Dict("file" => upload(), "title" => "Test"))
        @test r.status == 201 && get(objects(Document); id = sx_v3_json(r)["id"]).collection_id == only_.id
        # test_forbidden_collection_with_single_choice_returns_422
        forbidden = v3_media_collection("Forbidden")
        sx_v3_problem(v3_media_create(sx_v3_client(adder), "document", Dict("file" => upload(), "title" => "Test", "collection_id" => string(forbidden.id)));
                      status = 422, errors = [Dict("loc" => ["collection"])])
        # test_missing_collection_with_multiple_choices_returns_422, test_forbidden_collection_returns_422
        a, b = v3_media_collection("A"), v3_media_collection("B")
        adder2 = v3_media_grant!(cms_user("adder2"), Document, "add_document", a, b)
        sx_v3_problem(v3_media_create(sx_v3_client(adder2), "document", Dict("file" => upload(), "title" => "Test")); status = 422,
                      errors = [Dict("loc" => ["collection"])])
        sx_v3_problem(v3_media_create(sx_v3_client(adder2), "document", Dict("file" => upload(), "title" => "Test", "collection_id" => string(forbidden.id)));
                      status = 422, errors = [Dict("loc" => ["collection"])])
        # test_bad_extension_returns_422
        override_settings(; WAGTAILDOCS_EXTENSIONS = ["pdf"]) do
            sx_v3_problem(v3_media_create(c, "document", Dict("file" => upload(), "title" => "Test")); status = 422, errors = [Dict("loc" => ["file"])])
        end
    end
end

@testset "TestV3DocumentUpdateAndDelete" begin
    v3_media_block() do
        document = v3_media_doc(; title = "Original")
        # test_anonymous_returns_401
        sx_v3_problem(v3_media_patch(Client(), "document", document.id, Dict("title" => "Changed")); status = 401)
        c, _ = sx_v3_superclient()
        # test_superuser_can_update_title, test_partial_update_leaves_collection_and_file_unchanged
        file_before = string(document.file.name)
        r = v3_media_patch(c, "document", document.id, Dict("title" => "Changed"))
        @test r.status == 200 && sx_v3_json(r)["title"] == "Changed"
        d2 = get(objects(Document); id = document.id)
        @test d2.title == "Changed" && d2.collection_id == document.collection_id && string(d2.file.name) == file_before
        # test_audit_log
        @test "wagtail.edit" in v3_media_logs(document)
        # test_unknown_id_returns_404
        @test v3_media_patch(c, "document", 999999, Dict("title" => "x")).status == 404
        # test_cannot_edit_other_users_document_without_change_permission
        other = v3_media_grant!(cms_user("other"), Document, "add_document", v3_media_root())
        sx_v3_problem(v3_media_patch(sx_v3_client(other), "document", document.id, Dict("title" => "Theirs")); status = 403,
                      detail_contains = "You do not have permission to perform the 'edit' action on this object.")
        # test_user_without_delete_permission_gets_403
        sx_v3_problem(v3_media_delete(sx_v3_client(other), "document", document.id); status = 403,
                      detail_contains = "You do not have permission to perform the 'delete' action on this object.")
        # test_uploader_with_add_permission_can_edit_own_document, ..._can_delete_own_document
        mine = v3_media_doc(; uploaded_by_user_id = other.id)
        @test v3_media_patch(sx_v3_client(other), "document", mine.id, Dict("title" => "Mine")).status == 200
        @test v3_media_delete(sx_v3_client(other), "document", mine.id).status == 204
        # test_superuser_can_delete, test_audit_log
        @test v3_media_delete(c, "document", document.id).status == 204
        @test first(filter(objects(Document); id = document.id)) === nothing
        @test "wagtail.delete" in v3_media_logs(document)
    end
end

end # testset
