# The collections admin (src/admin/collections.jl, #415), with Wagtail's own tests ported:
# wagtail/admin/tests/test_collections_views.py (the collection tree, adding, editing, moving and deleting collections, the
# collection privacy dialog and its status labels), the Settings menu's Collections item, and the admin URL finder for
# collections (#429). Wagtail's test classes are the testsets, their test methods comments. Left out, each noted where it
# would be: Wagtail's privacy-switch.js script tag and the dialog's heading-less soup checks (JuangoCMS renders the
# dialog's body itself).
# julia --project=test lib/JuangoCMS/test/cms_collections.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

# --- helpers (all named co_: test files share one process) -----------------------------------------------------------

co_url(name; kw...) = reverse_url("cmsadmin:" * name; kw...)
co_json(r) = Juango.JSON.parse(text(r))
"Django's assertRedirects (without fetching the target)."
co_redirects(r, url) = r.status == 302 && Juango.getheader(r, "Location") == url
"Wagtail's permission_denied: a redirect to the dashboard, with a message."
co_denied(c, r) = co_redirects(r, co_url("home")) && "Sorry, you do not have permission to access this area." in cms_messages(c, r)
co_root() = get(objects(Collection); depth = 1)
co_reload(c) = get(objects(Collection); id = c.id)
co_add(parent, name) = Juango.add_child!(co_reload(parent), Collection(; name = name))
co_parent(c) = Juango.get_parent(co_reload(c))
co_names(r) = [c.name for c in r.context["object_list"]]
co_field_names(form) = [f.name for f in form.fields]
co_field(form, name) = form.fields[findfirst(f -> f.name === Symbol(name), form.fields)]
co_breadcrumbs(r) = [(b["url"], b["title"]) for b in r.context["breadcrumbs"]]
co_perm(code) = code == "access_admin" ? get(objects(Juango.Permission); codename = "access_admin") :
                get(objects(Juango.Permission); content_type = get_for_model(Collection), codename = code)
co_client(u) = (c = Client(); force_login!(c, u); c)

"Wagtail's TestCase without a fixture: the cms app, its root collection, the root and home pages and the default site."
function co_block(f; kw...)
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
            delete!(filter(objects(Juango.User); username__startswith = "co-"))
        end
    end
end

"Wagtail's CollectionInstanceTestUtils.setUp: Finance, Marketing (Digital and Direct Mail below it), a marketing user."
function co_instance_setup()
    root = co_root()
    finance = co_add(root, "Finance")
    marketing = co_add(root, "Marketing")
    sub = co_add(marketing, "Digital Marketing")
    sub2 = co_add(marketing, "Direct Mail Marketing")
    group = create(Juango.Group; name = "cmstest Marketing Group")
    Juango.add!(group.permissions, co_perm("access_admin"))
    user = Juango.create_user("co-marketing", "marketing@example.com")
    Juango.add!(user.groups, group)
    (; root, finance, marketing, sub, sub2, group, user,
       add = co_perm("add_collection"), change = co_perm("change_collection"), delete = co_perm("delete_collection"))
end
co_grant(s, collection, perm) = create(GroupCollectionPermission; group = s.group, collection = collection, permission = perm)

# --- TestCollectionsIndexViewAsSuperuser ----------------------------------------------------------------------------------

@testset "TestCollectionsIndexViewAsSuperuser" begin
    co_block() do
        c = Client(); cms_login(c)
        # test_simple
        r = get(c, co_url("collections_index"))
        @test r.status == 200 && assert_template_used(r, "cms/admin/generic/index.html")
        # (initially no collections listed: the root isn't shown)
        @test occursin("No collections have been created.", text(r))
        co_add(co_root(), "Holiday snaps")
        r = get(c, co_url("collections_index"))
        @test r.status == 200 && assert_template_used(r, "cms/admin/generic/index.html")
        @test !occursin("No collections have been created.", text(r)) && occursin("Holiday snaps", text(r))
        @test co_breadcrumbs(r) == [("", "Collections")]
    end
    co_block() do
        c = Client(); cms_login(c)
        # test_ordering
        for n in ("Milk", "Bread", "Avocado")
            co_add(co_root(), n)
        end
        @test co_names(get(c, co_url("collections_index"))) == ["Avocado", "Bread", "Milk"]
    end
    co_block() do
        c = Client(); cms_login(c)
        # test_nested_ordering
        vegetables = co_add(co_root(), "Vegetable")
        co_add(vegetables, "Spinach"); co_add(vegetables, "Cucumber")
        animals = co_add(co_root(), "Animal")
        co_add(animals, "Dog"); co_add(animals, "Cat")
        @test co_names(get(c, co_url("collections_index"))) == ["Animal", "Cat", "Dog", "Vegetable", "Cucumber", "Spinach"]
    end
end

# --- TestCollectionsIndexView ---------------------------------------------------------------------------------------------

@testset "TestCollectionsIndexView" begin
    co_block() do
        s = co_instance_setup()
        c = co_client(s.user)
        # test_marketing_user_no_permissions
        @test co_denied(c, get(c, co_url("collections_index")))
        # test_marketing_user_with_change_permission
        g = co_grant(s, s.marketing, s.change)
        r = get(c, co_url("collections_index"))
        @test r.status == 200 && co_names(r) == ["Marketing", "Digital Marketing", "Direct Mail Marketing"]
        @test !occursin("Finance", text(r)) && !occursin("Add a collection", text(r))
        delete!(g)
        # test_marketing_user_with_add_permission
        g = co_grant(s, s.marketing, s.add)
        r = get(c, co_url("collections_index"))
        @test r.status == 200 && co_names(r) == ["Marketing", "Digital Marketing", "Direct Mail Marketing"]
        @test !occursin("Finance", text(r)) && occursin("Add a collection", text(r))
        delete!(g)
        # test_marketing_user_with_delete_permission
        g = co_grant(s, s.marketing, s.delete)
        r = get(c, co_url("collections_index"))
        @test r.status == 200 && co_names(r) == ["Marketing", "Digital Marketing", "Direct Mail Marketing"]
        @test !occursin("Finance", text(r)) && !occursin("Add a collection", text(r))
        delete!(g)
        # test_marketing_user_with_add_permission_on_root (the root isn't shown)
        co_grant(s, s.root, s.add)
        r = get(c, co_url("collections_index"))
        @test r.status == 200 && co_names(r) == ["Finance", "Marketing", "Digital Marketing", "Direct Mail Marketing"]
        @test occursin("Add a collection", text(r))
    end
end

# --- TestAddCollectionAsSuperuser -----------------------------------------------------------------------------------------

@testset "TestAddCollectionAsSuperuser" begin
    co_block() do
        c = Client(); cms_login(c)
        root = co_root()
        # test_get
        r = get(c, co_url("collections_add"))
        @test r.status == 200 && occursin(root.name, text(r))
        @test co_breadcrumbs(r) == [("/admin/collections/", "Collections"), ("", "New: Collection")]
        # test_post
        r = post(c, co_url("collections_add"), Dict("name" => "Holiday snaps", "parent" => string(root.id)))
        @test co_redirects(r, co_url("collections_index"))
        @test count(filter(objects(Collection); name = "Holiday snaps")) == 1
        @test co_parent(get(objects(Collection); name = "Holiday snaps")) == root
    end
end

# --- TestAddCollection ----------------------------------------------------------------------------------------------------

@testset "TestAddCollection" begin
    co_block() do
        s = co_instance_setup()
        c = co_client(s.user)
        # test_marketing_user_no_permissions
        @test co_denied(c, get(c, co_url("collections_add")))
        # test_marketing_user_with_add_permission
        co_grant(s, s.marketing, s.add)
        r = post(c, co_url("collections_add"), Dict("name" => "Affiliate Marketing", "parent" => string(s.marketing.id)))
        @test co_redirects(r, co_url("collections_index"))
        @test count(filter(objects(Collection); name = "Affiliate Marketing")) == 1
        @test co_parent(get(objects(Collection); name = "Affiliate Marketing")) == co_reload(s.marketing)
        # test_marketing_user_cannot_add_outside_their_hierarchy (this user can't add to the root collection)
        r = post(c, co_url("collections_add"), Dict("name" => "Affiliate Marketing", "parent" => string(s.root.id)))
        @test r.context["form"].errors[:parent] == ["Select a valid choice. That choice is not one of the available choices."]
    end
end

# --- TestEditCollectionAsSuperuser ----------------------------------------------------------------------------------------

@testset "TestEditCollectionAsSuperuser" begin
    co_block() do
        c = Client(); user = cms_login(c)
        root = co_root()
        collection = co_add(root, "Holiday snaps")
        l1 = co_add(root, "Level 1"); l2 = co_add(l1, "Level 2"); l3 = co_add(l2, "Level 3")
        # test_get
        r = get(c, co_url("collections_edit"; pk = collection.id))
        @test r.status == 200 && occursin(co_url("collections_delete"; pk = collection.id), text(r))
        @test co_breadcrumbs(r) == [("/admin/collections/", "Collections"), ("", string(collection))]
        # test_cannot_edit_root_collection
        @test get(c, co_url("collections_edit"; pk = root.id)).status == 404
        # test_admin_url_finder
        @test get_edit_url(AdminURLFinder(user), co_reload(l2)) == "/admin/collections/$(l2.id)/"
        # test_get_nonexistent_collection
        @test get(c, co_url("collections_edit"; pk = 100000)).status == 404
        # test_move_collection
        post(c, co_url("collections_edit"; pk = l2.id), Dict("name" => "Level 2", "parent" => string(root.id)))
        @test co_parent(l2).id == root.id
        # test_cannot_move_parent_collection_to_descendant
        post(c, co_url("collections_edit"; pk = l2.id), Dict("name" => "Level 2", "parent" => string(l1.id)))   # (back under Level 1)
        r = post(c, co_url("collections_edit"; pk = l2.id), Dict("name" => "Level 2", "parent" => string(l3.id)))
        @test "The collection could not be saved due to errors." in cms_messages(c, r)
        @test occursin("Please select another parent", text(r))
        # test_rename_collection
        r = post(c, co_url("collections_edit"; pk = collection.id), Dict("name" => "Skiing photos", "parent" => string(root.id)))
        @test co_redirects(r, co_url("collections_index"))
        @test co_reload(collection).name == "Skiing photos"
        # (the URL finder gives nothing to a user who may not change the collection)
        s = co_instance_setup()
        @test get_edit_url(AdminURLFinder(s.user), co_reload(l2)) === nothing
        co_grant(s, s.marketing, s.change)
        @test get_edit_url(AdminURLFinder(get(objects(Juango.User); id = s.user.id)), co_reload(s.sub)) == "/admin/collections/$(s.sub.id)/"
    end
end

# --- TestEditCollection ---------------------------------------------------------------------------------------------------

"TestEditCollection.setUp: the marketing group may change and add collections at Marketing."
function co_edit_setup()
    s = co_instance_setup()
    change = co_grant(s, s.marketing, s.change)
    add = co_grant(s, s.marketing, s.add)
    (s, change, add, co_client(s.user))
end

@testset "TestEditCollection" begin
    co_block() do
        s, change, add, c = co_edit_setup()
        # test_marketing_user_no_change_permission
        delete!(change)
        @test co_denied(c, get(c, co_url("collections_edit"; pk = s.marketing.id)))
        # test_marketing_user_no_change_permission_post
        @test co_denied(c, post(c, co_url("collections_edit"; pk = s.marketing.id), Dict{String,Any}()))
    end
    co_block() do
        s, change, add, c = co_edit_setup()
        # test_marketing_user_can_move_collection
        r = get(c, co_url("collections_edit"; pk = s.sub.id))
        @test r.status == 200
        form = r.context["form"]
        @test co_field(form, :name).widget isa Juango.TextInput
        @test nameof(typeof(co_field(form, :parent).widget)) === :SelectWithDisabledOptions
        post(c, co_url("collections_edit"; pk = s.sub.id), Dict("name" => "New Collection Name", "parent" => string(s.sub2.id)))
        @test co_reload(s.sub).name == "New Collection Name"
        @test co_parent(s.sub) == co_reload(s.sub2)
    end
    co_block() do
        s, change, add, c = co_edit_setup()
        delete!(add)
        # test_marketing_user_cannot_move_collection_if_no_add_permission
        r = get(c, co_url("collections_edit"; pk = s.sub.id))
        @test r.status == 200 && co_field_names(r.context["form"]) == [:name]
        # test_marketing_user_cannot_move_collection_if_no_add_permission_post
        post(c, co_url("collections_edit"; pk = s.sub.id), Dict("name" => "New Collection Name", "parent" => string(s.sub2.id)))
        edited = co_reload(s.sub)
        @test edited.name == "New Collection Name" && co_parent(edited) == co_reload(s.marketing)
    end
    co_block() do
        s, change, add, c = co_edit_setup()
        # test_cannot_move_parent_collection_to_descendant
        post(c, co_url("collections_edit"; pk = s.marketing.id), Dict("name" => "New Collection Name", "parent" => string(s.sub2.id)))
        @test co_parent(s.marketing) == co_reload(s.root)
    end
    # test_marketing_user_cannot_move_collection_permissions_are_assigned_to, and
    # test_cannot_move_collection_permissions_are_assigned_to_with_minimal_permission (without "add" at Marketing)
    for minimal in (false, true)
        co_block() do
            s, change, add, c = co_edit_setup()
            minimal && delete!(add)
            co_grant(s, s.finance, s.add)      # (a valid destination)
            r = get(c, co_url("collections_edit"; pk = s.marketing.id))
            @test r.status == 200 && co_field_names(r.context["form"]) == [:name]
            @test !occursin(co_url("collections_delete"; pk = s.marketing.id), text(r))
        end
    end
    # test_marketing_user_cannot_move_collection_permissions_are_assigned_to_post, and
    # test_cannot_move_collection_permissions_are_assigned_to_with_minimal_permission_post
    for minimal in (false, true)
        co_block() do
            s, change, add, c = co_edit_setup()
            minimal && delete!(add)
            co_grant(s, s.finance, s.add)
            # (nodes lower in the tree can be moved)
            post(c, co_url("collections_edit"; pk = s.sub.id), Dict("name" => "Moved Sub", "parent" => string(s.finance.id)))
            @test co_parent(s.sub) == co_reload(s.finance)
            # (but not the one the edit permission was given at: the move is ignored)
            post(c, co_url("collections_edit"; pk = s.marketing.id), Dict("name" => s.marketing.name, "parent" => string(s.finance.id)))
            @test co_parent(s.marketing) == co_reload(s.root)
        end
    end
    co_block() do
        s, change, add, c = co_edit_setup()
        # test_page_shows_delete_link_only_if_delete_permitted
        delete_url = co_url("collections_delete"; pk = s.sub.id)
        @test !occursin(delete_url, text(get(c, co_url("collections_edit"; pk = s.sub.id))))
        # (a delete permission on another collection: checked against the tree, wagtail#10084)
        co_grant(s, s.sub2, s.delete)
        @test !occursin(delete_url, text(get(c, co_url("collections_edit"; pk = s.sub.id))))
        # (at the parent collection)
        co_grant(s, s.marketing, s.delete)
        @test occursin(delete_url, text(get(c, co_url("collections_edit"; pk = s.sub.id))))
    end
end

# --- TestDeleteCollectionAsSuperuser --------------------------------------------------------------------------------------

@testset "TestDeleteCollectionAsSuperuser" begin
    co_block() do
        c = Client(); cms_login(c)
        root = co_root()
        collection = co_add(root, "Holiday snaps")
        # test_get
        r = get(c, co_url("collections_delete"; pk = collection.id))
        @test r.status == 200 && assert_template_used(r, "cms/admin/generic/confirm_delete.html")
        @test isempty(get(r.context, "breadcrumbs", Any[]))
        @test occursin("Are you sure you want to delete this collection?", text(r))
        # test_cannot_delete_root_collection
        @test get(c, co_url("collections_delete"; pk = root.id)).status == 404
        # test_get_nonexistent_collection
        @test get(c, co_url("collections_delete"; pk = 100000)).status == 404
        # test_get_nonempty_collection
        d = create(Document; title = "Test document", collection = collection)
        r = get(c, co_url("collections_delete"; pk = collection.id))
        @test r.status == 200 && assert_template_used(r, "cms/admin/collections/delete_not_empty.html")
        @test occursin("1 document", text(r))
        # test_post_nonempty_collection
        @test post(c, co_url("collections_delete"; pk = collection.id)).status == 403
        @test exists(filter(objects(Collection); id = collection.id))
        delete!(d)
        # test_get_collection_with_descendent
        child = co_add(collection, "Test collection")
        r = get(c, co_url("collections_delete"; pk = collection.id))
        @test r.status == 200 && assert_template_used(r, "cms/admin/collections/delete_not_empty.html")
        @test occursin("1 descendant collection", text(r))
        # test_post_collection_with_descendant
        @test post(c, co_url("collections_delete"; pk = collection.id)).status == 403
        @test exists(filter(objects(Collection); id = collection.id))
        Juango.delete_node!(co_reload(child))
        # test_post
        r = post(c, co_url("collections_delete"; pk = collection.id))
        @test co_redirects(r, co_url("collections_index"))
        @test "Collection 'Holiday snaps' deleted." in cms_messages(c, r)
        @test !exists(filter(objects(Collection); id = collection.id))
        # test_post_root_collection
        @test post(c, co_url("collections_delete"; pk = root.id)).status == 404
        @test exists(filter(objects(Collection); id = root.id))
        # (images in a collection count too: Wagtail's images describe_collection_contents hook)
        holiday = co_add(root, "Holiday snaps")
        png = JuangoCMS.Imaging.save_as_png(JuangoCMS.Imaging.Raster(4, 3, (255, 255, 255, 255)))
        create(Image; title = "Test image", collection = holiday, file = Juango.UploadedFile("co.png", png; content_type = "image/png"))
        r = get(c, co_url("collections_delete"; pk = holiday.id))
        @test assert_template_used(r, "cms/admin/collections/delete_not_empty.html") && occursin("1 image", text(r))
        @test occursin(co_url("images_index") * "?collection_id=$(holiday.id)", text(r))
    end
end

# --- TestDeleteCollection -------------------------------------------------------------------------------------------------

@testset "TestDeleteCollection" begin
    co_block() do
        s = co_instance_setup()
        co_grant(s, s.marketing, s.delete)
        c = co_client(s.user)
        # test_get
        r = get(c, co_url("collections_delete"; pk = s.sub.id))
        @test r.status == 200 && assert_template_used(r, "cms/admin/generic/confirm_delete.html")
        # test_cannot_delete_someone_elses_collection
        @test get(c, co_url("collections_delete"; pk = s.finance.id)).status == 404
        # test_cannot_delete_someone_elses_collection_post
        @test post(c, co_url("collections_delete"; pk = s.finance.id)).status == 404
        @test exists(filter(objects(Collection); id = s.finance.id))
        # test_cannot_delete_their_own_root_collection
        @test get(c, co_url("collections_delete"; pk = s.marketing.id)).status == 404
        # test_cannot_delete_their_own_root_collection_post
        @test post(c, co_url("collections_delete"; pk = s.marketing.id)).status == 404
        @test exists(filter(objects(Collection); id = s.marketing.id))
        # test_cannot_delete_collection_with_descendants
        another = co_add(s.sub, "Another collection")
        r = get(c, co_url("collections_delete"; pk = s.sub.id))
        @test r.status == 200 && assert_template_used(r, "cms/admin/collections/delete_not_empty.html")
        # test_cannot_delete_collection_with_descendants_post
        @test post(c, co_url("collections_delete"; pk = s.sub.id)).status == 403
        @test exists(filter(objects(Collection); id = s.sub.id))
        Juango.delete_node!(co_reload(another))
        # test_post
        r = post(c, co_url("collections_delete"; pk = s.sub.id))
        @test co_redirects(r, co_url("collections_index"))
        @test !exists(filter(objects(Collection); id = s.sub.id))
    end
end

# --- TestSetCollectionPrivacy ---------------------------------------------------------------------------------------------

@testset "TestSetCollectionPrivacy" begin
    co_block() do
        s = co_instance_setup()
        co_grant(s, s.marketing, s.change)
        c = Client(); cms_login(c)
        # test_privacy_for_collection
        r = get(c, co_url("collections_set_privacy"; pk = s.finance.id))
        @test r.status == 200 && assert_template_used(r, "cms/admin/shared/set_privacy.html")
        @test r.context["object"] == s.finance
        @test r.context["action_url"] == "/admin/collections/$(s.finance.id)/privacy/"
        @test co_json(r)["step"] == "set_privacy"
        # test_get_as_ordinary_user
        mc = co_client(s.user)
        @test get(mc, co_url("collections_set_privacy"; pk = s.marketing.id)).status == 200
        @test co_redirects(get(mc, co_url("collections_set_privacy"; pk = s.finance.id)), co_url("home"))
        # test_set_privacy_as_superuser
        r = post(c, co_url("collections_set_privacy"; pk = s.finance.id), Dict("restriction_type" => "password", "password" => "password123"))
        @test r.status == 200
        j = co_json(r)
        @test j["step"] == "set_privacy_done" && j["is_public"] == false
        restriction = get(objects(CollectionViewRestriction); collection_id = s.finance.id)
        @test restriction.restriction_type == "password" && restriction.password == "password123"
        # test_set_privacy_as_ordinary_user
        r = post(mc, co_url("collections_set_privacy"; pk = s.marketing.id), Dict("restriction_type" => "password", "password" => "password123"))
        @test r.status == 200 && exists(filter(objects(CollectionViewRestriction); collection_id = s.marketing.id))
        delete!(restriction)
        r = post(mc, co_url("collections_set_privacy"; pk = s.finance.id), Dict("restriction_type" => "password", "password" => "password123"))
        @test co_redirects(r, co_url("home"))
        @test !exists(filter(objects(CollectionViewRestriction); collection_id = s.finance.id))
        # (JuangoCMS: "none" takes the restriction away again)
        r = post(mc, co_url("collections_set_privacy"; pk = s.marketing.id), Dict("restriction_type" => "none"))
        @test co_json(r)["is_public"] == true && !exists(filter(objects(CollectionViewRestriction); collection_id = s.marketing.id))
        # test_get_private_child
        create(CollectionViewRestriction; collection = s.root, restriction_type = "password", password = "password123")
        r = get(c, co_url("collections_set_privacy"; pk = s.sub.id))
        @test r.status == 200 && assert_template_used(r, "cms/admin/collection_privacy/ancestor_privacy.html")
        html = co_json(r)["html"]
        @test occursin("This collection has been made private by a parent collection.", html)
        # (no heading: the dialog has one already)
        @test !occursin("<header", html) && !occursin("<h1", html)
        # (a link to the edit page of the collection with the restriction)
        m = match(r"<a href=\"([^\"]*)\"", html)
        @test m !== nothing && m.captures[1] == co_url("collections_edit"; pk = s.root.id)
    end
end

# --- TestCollectionPrivacyStatusLabels ------------------------------------------------------------------------------------

@testset "TestCollectionPrivacyStatusLabels" begin
    co_block() do
        c = Client(); cms_login(c)
        root = co_root()
        public_collection = co_add(root, "Public_photos1")
        private_collection = co_add(root, "Private_photos1")
        create(CollectionViewRestriction; collection = private_collection, restriction_type = "login")
        sub_private = co_add(private_collection, "Sub_private_photos1")
        sub_public = co_add(public_collection, "Sub_public_photos1")
        # test_admin_displays_private_tag_for_private_base_collections
        h = text(get(c, co_url("collections_edit"; pk = private_collection.id)))
        @test occursin("class=\"privacy-indicator private\"", h) && !occursin("class=\"privacy-indicator \"", h)
        # test_admin_displays_private_tag_for_private_sub_collections
        h = text(get(c, co_url("collections_edit"; pk = sub_private.id)))
        @test occursin("class=\"privacy-indicator private\"", h) && !occursin("class=\"privacy-indicator public\"", h)
        # test_admin_displays_public_tag_for_public_base_collections
        h = text(get(c, co_url("collections_edit"; pk = public_collection.id)))
        @test occursin("class=\"privacy-indicator public\"", h) && !occursin("class=\"privacy-indicator private\"", h)
        # test_admin_displays_public_tag_for_public_sub_collections
        h = text(get(c, co_url("collections_edit"; pk = sub_public.id)))
        @test occursin("class=\"privacy-indicator public\"", h) && !occursin("class=\"privacy-indicator private\"", h)
    end
end

# --- the Settings menu's Collections item (Wagtail's CollectionsMenuItem) ---------------------------------------------------

@testset "Collections menu item" begin
    co_block() do
        s = co_instance_setup()
        admin = cms_user("test@email.com"; superuser = true)
        co_req(u) = (r = get(RequestFactory(), "/admin"); r.user = u; r)
        settings_children(u) = [ch["name"] for d in menu_items_for_request(JuangoCMS.ADMIN_MENU, co_req(u)) if get(d, "name", "") == "settings"
                                for ch in d["children"]]
        @test "collections" in settings_children(admin)
        # (a user with no collection permissions sees no Collections item, and here no Settings menu)
        @test !("collections" in settings_children(s.user))
        co_grant(s, s.marketing, s.delete)
        @test "collections" in settings_children(get(objects(Juango.User); id = s.user.id))
        # (construct_settings_menu changes the Settings menu: Wagtail's construct_*_menu hooks, #429)
        names = with_hook("construct_settings_menu", (req, items) -> filter!(i -> i["name"] != "collections", items)) do
            settings_children(admin)
        end
        @test !("collections" in names)
    end
end
