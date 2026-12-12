# Clusters (src/cluster/*.jl), with django-modelcluster's own tests ported: tests/tests/test_cluster.py,
# test_serialize.py, test_copy_child_relations.py, test_copy_cluster.py, test_cluster_form.py, test_formset.py and
# test_fixture_loading.py, on its test models (tests/models.py) as McBand, McBandMember, ... below.
#
# Not ported: test_tag.py and the tags/tagged_items of Place and Article (modelcluster's ClusterTaggableManager over
# taggit; Juango's taggit has no in-memory tag manager). Python's 0-based indexes are 1-based here (Juango's
# querysets'), and the other differences are noted where they are.
# julia --project=test lib/JuangoCMS/test/cms_cluster.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module McClusterTests
using Juango, JuangoCMS
export McBand, McBandMember, McAlbum, McSong, McRecordLabel, McPlace, McRestaurant, McSeafoodRestaurant, McDish, McWine, McChef,
       McMenuItem, McReview, McLog, McLogCategory, McDocument, McNewsPaper, McComment, McArticle, McAuthor, McCategory, McGallery,
       McGalleryImage, McHouse, McFeature, McRoom, McPerson

@model struct McBand
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_band")
end
@model struct McPlace
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_place")
end
@model struct McChef
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_chef")
end
@model struct McRestaurant <: McPlace
    serves_hot_dogs = BooleanField(default = false)
    proprietor = ForeignKey(McChef; null = true, blank = true, on_delete = :SET_NULL, related_name = :restaurants)
    Meta(app_label = "clustertests", table = "clustertests_restaurant")
end
@model struct McSeafoodRestaurant <: McRestaurant
    Meta(app_label = "clustertests", table = "clustertests_seafoodrestaurant")
end
@model struct McBandMember
    band = ParentalKey(McBand; related_name = :members, on_delete = :CASCADE)
    name = CharField(max_length = 255)
    favourite_restaurant = ForeignKey(McRestaurant; null = true, blank = true, on_delete = :SET_NULL)
    Meta(app_label = "clustertests", table = "clustertests_bandmember", unique_together = [[:band, :name]])
end
@model struct McRecordLabel
    name = CharField(max_length = 200)
    range = SmallIntegerField(default = 5, blank = true)
    Meta(app_label = "clustertests", table = "clustertests_recordlabel")
end
@model struct McAlbum
    band = ParentalKey(McBand; related_name = :albums)
    name = CharField(max_length = 255)
    release_date = DateField(null = true, blank = true)
    sort_order = IntegerField(null = true, blank = true, editable = false)
    label = ForeignKey(McRecordLabel; blank = true, null = true, on_delete = :SET_NULL)
    Meta(app_label = "clustertests", table = "clustertests_album", ordering = ["sort_order"], sort_order_field = :sort_order)
end
# (Orderable: the sort_order field and its ordering, as Song's own in modelcluster's tests)
@model struct McSong <: Orderable
    album = ParentalKey(McAlbum; related_name = :songs)
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_song")
end
@model struct McDish
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_dish")
end
@model struct McWine
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_wine")
end
@model struct McMenuItem
    restaurant = ParentalKey(McRestaurant; related_name = :menu_items, on_delete = :CASCADE)
    dish = ForeignKey(McDish; related_name = "+", on_delete = :CASCADE)
    price = DecimalField(max_digits = 6, decimal_places = 2)
    recommended_wine = ForeignKey(McWine; null = true, blank = true, on_delete = :SET_NULL, related_name = "+")
    Meta(app_label = "clustertests", table = "clustertests_menuitem")
end
@model struct McReview
    place = ParentalKey(McPlace; related_name = :reviews, on_delete = :CASCADE)
    author = CharField(max_length = 255)
    body = TextField()
    Meta(app_label = "clustertests", table = "clustertests_review")
end
@model struct McLog
    time = DateTimeField(blank = true, null = true)
    data = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_log")
end
@model struct McLogCategory
    log = ParentalKey(McLog; related_name = :categories, on_delete = :CASCADE)
    name = CharField(max_length = 32)
    Meta(app_label = "clustertests", table = "clustertests_logcategory",
         constraints = [UniqueConstraint(fields = [:log, :name], name = "mc_unique_log_category")])
end
@model struct McDocument
    title = CharField(max_length = 255)
    file = FileField(upload_to = "documents")
    Meta(app_label = "clustertests", table = "clustertests_document")
end
@model struct McNewsPaper
    title = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_newspaper")
end
@model struct McComment
    content = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_comment")
end
@model struct McAuthor
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_author", ordering = ["name"])
end
@model struct McCategory
    name = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_category")
end
@model struct McArticle
    paper = ParentalKey(McNewsPaper; blank = true, null = true, on_delete = :CASCADE)
    title = CharField(max_length = 255)
    authors = ParentalManyToManyField(McAuthor; related_name = :articles_by_author)
    categories = ParentalManyToManyField(McCategory; related_name = :articles_by_category)
    related_articles = ParentalManyToManyField(:McArticle; serialize = false, blank = true)
    view_count = no_serialize(IntegerField(null = true, blank = true))
    comments = ManyToManyField(McComment; related_name = :comments, blank = true)
    Meta(app_label = "clustertests", table = "clustertests_article")
end
@model struct McGallery
    title = CharField(max_length = 255)
    Meta(app_label = "clustertests", table = "clustertests_gallery")
end
@model struct McGalleryImage
    gallery = ParentalKey(McGallery; related_name = :images, on_delete = :CASCADE)
    image = FileField()
    Meta(app_label = "clustertests", table = "clustertests_galleryimage")
end
# (for the FakeQuerySet prefetch_related tests)
@model struct McFeature
    name = CharField(max_length = 255)
    desirability = PositiveIntegerField()
    Meta(app_label = "clustertests", table = "clustertests_feature", ordering = ["-desirability"])
end
@model struct McRoom
    name = CharField(max_length = 50)
    features = ParentalManyToManyField(McFeature; blank = true, related_name = :rooms)
    Meta(app_label = "clustertests", table = "clustertests_room", ordering = ["id"])
end
@model struct McPerson
    name = CharField(max_length = 50)
    houses = ParentalManyToManyField(:McHouse; related_name = :occupants)
    Meta(app_label = "clustertests", table = "clustertests_person", ordering = ["id"])
end
@model struct McHouse
    name = CharField(max_length = 50)
    address = CharField(max_length = 255)
    owner = ForeignKey(McPerson; on_delete = :SET_NULL, null = true)
    main_room = OneToOneField(McRoom; on_delete = :SET_NULL, related_name = :main_room_of, null = true)
    Meta(app_label = "clustertests", table = "clustertests_house", ordering = ["id"])
end
end # module McClusterTests
using .McClusterTests

redirect_stdout(devnull) do
    ms = Any[McBand, McPlace, McChef, McRestaurant, McSeafoodRestaurant, McBandMember, McRecordLabel, McAlbum, McSong, McDish,
             McWine, McMenuItem, McReview, McLog, McLogCategory, McDocument, McNewsPaper, McComment, McAuthor, McCategory,
             McArticle, through(McArticle, :authors), through(McArticle, :categories), through(McArticle, :related_articles),
             through(McArticle, :comments), McGallery, McGalleryImage, McFeature, McRoom, through(McRoom, :features), McPerson,
             McHouse, through(McPerson, :houses)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

"A block of modelcluster's TestCase: the cms app installed (no fixture), the tables emptied after."
mc_block(f; kw...) = cms_block(f; fixture = false, kw...)
"Each object's `name` (modelcluster's `[x.name for x in ...]`)."
mc_names(xs) = [x.name for x in xs]
"The child relation of McBand for `model` (modelcluster's band_child_rels_by_model)."
mc_band_rel(model) = only(r for r in child_relations(McBand) if r.model === model)

# --- test_cluster.py ---------------------------------------------------------------------------------------------

"ClusterTest.setUpClass: two chefs and their restaurants."
function mc_restaurants()
    gordon = create(McChef; name = "Gordon Ramsay")
    strawberry = create(McRestaurant; name = "Strawberry Fields", proprietor = gordon)
    marco = create(McChef; name = "Marco Pierre White")
    submarine = create(McRestaurant; name = "The Yellow Submarine", proprietor = marco)
    (; gordon, strawberry, marco, submarine)
end

@testset "modelcluster: ClusterTest" begin
    mc_block() do
        r = mc_restaurants()

        # test_can_create_cluster
        beatles = McBand(name = "The Beatles")
        @test 0 == count(beatles.members)
        beatles.members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")]
        # we should be able to query this relation using (some) queryset methods
        @test 2 == count(beatles.members)
        @test "John Lennon" == get_queryset(beatles.members)[1].name
        @test "Paul McCartney" == filter(beatles.members; name = "Paul McCartney")[1].name
        @test "Paul McCartney" == filter(beatles.members; name__exact = "Paul McCartney")[1].name
        @test "Paul McCartney" == filter(beatles.members; name__iexact = "paul mccartNEY")[1].name
        @test 0 == count(filter(beatles.members; name__lt = "B"))
        @test 1 == count(filter(beatles.members; name__lt = "M"))
        @test "John Lennon" == filter(beatles.members; name__lt = "M")[1].name
        @test 1 == count(filter(beatles.members; name__lt = "Paul McCartney"))
        @test "John Lennon" == filter(beatles.members; name__lt = "Paul McCartney")[1].name
        @test 2 == count(filter(beatles.members; name__lt = "Z"))
        @test 0 == count(filter(beatles.members; name__lte = "B"))
        @test 1 == count(filter(beatles.members; name__lte = "M"))
        @test "John Lennon" == filter(beatles.members; name__lte = "M")[1].name
        @test 2 == count(filter(beatles.members; name__lte = "Paul McCartney"))
        @test 2 == count(filter(beatles.members; name__lte = "Z"))
        @test 2 == count(filter(beatles.members; name__gt = "B"))
        @test 1 == count(filter(beatles.members; name__gt = "M"))
        @test "Paul McCartney" == filter(beatles.members; name__gt = "M")[1].name
        @test 0 == count(filter(beatles.members; name__gt = "Paul McCartney"))
        @test 2 == count(filter(beatles.members; name__gte = "B"))
        @test 1 == count(filter(beatles.members; name__gte = "M"))
        @test "Paul McCartney" == filter(beatles.members; name__gte = "M")[1].name
        @test 1 == count(filter(beatles.members; name__gte = "Paul McCartney"))
        @test "Paul McCartney" == filter(beatles.members; name__gte = "Paul McCartney")[1].name
        @test 0 == count(filter(beatles.members; name__gte = "Z"))
        @test 1 == count(filter(beatles.members; name__contains = "Cart"))
        @test "Paul McCartney" == filter(beatles.members; name__contains = "Cart")[1].name
        @test 1 == count(filter(beatles.members; name__icontains = "carT"))
        @test "Paul McCartney" == filter(beatles.members; name__icontains = "carT")[1].name
        @test 1 == count(filter(beatles.members; name__in = ["Paul McCartney", "Linda McCartney"]))
        @test "Paul McCartney" == filter(beatles.members; name__in = ["Paul McCartney", "Linda McCartney"])[1].name
        @test 1 == count(filter(beatles.members; name__startswith = "Paul"))
        @test "Paul McCartney" == filter(beatles.members; name__startswith = "Paul")[1].name
        @test 1 == count(filter(beatles.members; name__istartswith = "pauL"))
        @test "Paul McCartney" == filter(beatles.members; name__istartswith = "pauL")[1].name
        @test 1 == count(filter(beatles.members; name__endswith = "ney"))
        @test "Paul McCartney" == filter(beatles.members; name__endswith = "ney")[1].name
        @test 1 == count(filter(beatles.members; name__iendswith = "Ney"))
        @test "Paul McCartney" == filter(beatles.members; name__iendswith = "Ney")[1].name
        @test "Paul McCartney" == get(beatles.members; name = "Paul McCartney").name
        @test "Paul McCartney" == get(beatles.members; name__exact = "Paul McCartney").name
        @test "Paul McCartney" == get(beatles.members; name__iexact = "paul mccartNEY").name
        @test "John Lennon" == get(beatles.members; name__lt = "Paul McCartney").name
        @test "John Lennon" == get(beatles.members; name__lte = "M").name
        @test "Paul McCartney" == get(beatles.members; name__gt = "M").name
        @test "Paul McCartney" == get(beatles.members; name__gte = "Paul McCartney").name
        @test "Paul McCartney" == get(beatles.members; name__contains = "Cart").name
        @test "Paul McCartney" == get(beatles.members; name__icontains = "carT").name
        @test "Paul McCartney" == get(beatles.members; name__in = ["Paul McCartney", "Linda McCartney"]).name
        @test "Paul McCartney" == get(beatles.members; name__startswith = "Paul").name
        @test "Paul McCartney" == get(beatles.members; name__istartswith = "pauL").name
        @test "Paul McCartney" == get(beatles.members; name__endswith = "ney").name
        @test "Paul McCartney" == get(beatles.members; name__iendswith = "Ney").name
        @test "John Lennon" == get(beatles.members; name__regex = raw"n{2}").name
        @test "John Lennon" == get(beatles.members; name__iregex = raw"N{2}").name
        @test_throws DoesNotExist get(beatles.members; name = "Reginald Dwight")
        @test_throws Juango.MultipleObjectsReturned get(beatles.members)
        @test exists(filter(beatles.members; name = "Paul McCartney"))
        @test !exists(filter(beatles.members; name = "Reginald Dwight"))
        @test "John Lennon" == first(beatles.members).name
        @test "Paul McCartney" == last(beatles.members).name
        @test "John Lennon" == first(order_by(beatles.members, "name")).name
        @test "Paul McCartney" == first(order_by(beatles.members, "-name")).name
        # these should not exist in the database yet
        @test !exists(filter(objects(McBand); name = "The Beatles"))
        @test !exists(filter(objects(McBandMember); name = "John Lennon"))
        save!(beatles)
        # this should create database entries
        @test exists(filter(objects(McBand); name = "The Beatles"))
        @test exists(filter(objects(McBandMember); name = "John Lennon"))
        john_lennon = get(objects(McBandMember); name = "John Lennon")
        beatles.members = [john_lennon]
        # reassigning should take effect on the in-memory record
        @test 1 == count(beatles.members)
        # but not the database
        @test 2 == count(get(objects(McBand); name = "The Beatles").members)
        save!(beatles)
        # now updated in the database
        @test 1 == count(get(objects(McBand); name = "The Beatles").members)
        @test 1 == count(filter(objects(McBandMember); name = "John Lennon"))
        # removed member should be deleted from the db entirely
        @test 0 == count(filter(objects(McBandMember); name = "Paul McCartney"))
        # queries on beatles.members should now revert to SQL
        @test exists(extra(get_queryset(beatles.members); where = ["clustertests_bandmember.name='John Lennon'"]))
        # (and saving an object with nothing in memory runs no query for its relations)
        fresh = get(objects(McBand); name = "The Beatles")
        @test nq(() -> save!(fresh)) == 1
    end

    mc_block() do
        # test_filter_expression_token_clash_handling
        label = create(McRecordLabel; name = "Parlophone", range = 7)
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", label = label, sort_order = 1),
                                                          McAlbum(name = "With The Beatles", sort_order = 2),
                                                          McAlbum(name = "A Hard Day's Night", sort_order = 3)])
        @test count(filter(beatles.albums; label__range = 7)) == 1
        @test count(exclude(beatles.albums; label__range = 7)) == 2
    end

    mc_block() do
        r = mc_restaurants()
        mk() = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon", favourite_restaurant = r.strawberry),
                                                      McBandMember(name = "Paul McCartney", favourite_restaurant = r.submarine),
                                                      McBandMember(name = "George Harrison"), McBandMember(name = "Ringo Starr")])
        # test_values_list
        beatles = mk()
        # not specifying 'fields' gives a tuple of all field values: id, band_id, name, favourite_restaurant_id
        @test [(nothing, nothing, "Paul McCartney", r.submarine.id)] == collect(values_list(filter(beatles.members; name = "Paul McCartney")))
        NAME_ONLY_TUPLE = ("Paul McCartney",)
        @test [NAME_ONLY_TUPLE] == collect(values_list(filter(beatles.members; name = "Paul McCartney"), "name"))
        # 'fields' can span relationships using '__'
        members = values_list(get_queryset(beatles.members), "name", "favourite_restaurant__proprietor__name")
        @test collect(members) == [("John Lennon", "Gordon Ramsay"), ("Paul McCartney", "Marco Pierre White"),
                                   ("George Harrison", nothing), ("Ringo Starr", nothing)]
        # ordering on the related fields works too, and items with nothing come first
        @test collect(order_by(members, "favourite_restaurant__proprietor__name")) ==
              [("George Harrison", nothing), ("Ringo Starr", nothing), ("John Lennon", "Gordon Ramsay"), ("Paul McCartney", "Marco Pierre White")]
        # get(), first() and last() give a tuple after values_list()
        @test NAME_ONLY_TUPLE == get(values_list(filter(beatles.members; name = "Paul McCartney"), "name"))
        @test NAME_ONLY_TUPLE == first(values_list(filter(beatles.members; name = "Paul McCartney"), "name"))
        @test NAME_ONLY_TUPLE == last(values_list(filter(beatles.members; name = "Paul McCartney"), "name"))
        # and 'flat' works as it does in Django
        @test ["Paul McCartney"] == collect(values_list(filter(beatles.members; name = "Paul McCartney"), "name"; flat = true))
        # filtering or ordering after values_list() doesn't raise an error
        @test order_by(filter(values_list(beatles.members, "name"); name__contains = "n"), "name") isa FakeQuerySet

        # test_values
        beatles = mk()
        @test [Dict(:id => nothing, :band => nothing, :name => "Paul McCartney", :favourite_restaurant => r.submarine.id)] ==
              collect(values(filter(beatles.members; name = "Paul McCartney")))
        NAME_ONLY_DICT = Dict(:name => "Paul McCartney")
        @test [NAME_ONLY_DICT] == collect(values(filter(beatles.members; name = "Paul McCartney"), "name"))
        members = values(get_queryset(beatles.members), "name", "favourite_restaurant__proprietor__name")
        row(n, p) = Dict(:name => n, :favourite_restaurant__proprietor__name => p)
        @test collect(members) == [row("John Lennon", "Gordon Ramsay"), row("Paul McCartney", "Marco Pierre White"),
                                   row("George Harrison", nothing), row("Ringo Starr", nothing)]
        @test collect(order_by(members, "favourite_restaurant__proprietor__name")) ==
              [row("George Harrison", nothing), row("Ringo Starr", nothing), row("John Lennon", "Gordon Ramsay"), row("Paul McCartney", "Marco Pierre White")]
        @test NAME_ONLY_DICT == get(values(filter(beatles.members; name = "Paul McCartney"), "name"))
        @test NAME_ONLY_DICT == first(values(filter(beatles.members; name = "Paul McCartney"), "name"))
        @test NAME_ONLY_DICT == last(values(filter(beatles.members; name = "Paul McCartney"), "name"))
        @test order_by(filter(values(beatles.members, "name"); name__contains = "n"), "name") isa FakeQuerySet
    end

    mc_block() do
        # test_related_manager_assignment_ops
        beatles = McBand(name = "The Beatles")
        john = McBandMember(name = "John Lennon")
        paul = McBandMember(name = "Paul McCartney")
        add!(beatles.members, john)
        @test 1 == count(beatles.members)
        add!(beatles.members, paul)
        @test 2 == count(beatles.members)
        # ensure that duplicates are filtered
        add!(beatles.members, paul)
        @test 2 == count(beatles.members)
        remove!(beatles.members, john)
        @test 1 == count(beatles.members)
        @test paul === get_queryset(beatles.members)[1]
        george = create(beatles.members; name = "George Harrison")
        @test 2 == count(beatles.members)
        @test "George Harrison" == george.name
        set!(beatles.members, [john])
        @test 1 == count(beatles.members)
        @test john === get_queryset(beatles.members)[1]

        # test_can_pass_child_relations_as_constructor_kwargs
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        @test 2 == count(beatles.members)
        @test beatles === get_queryset(beatles.members)[1].band

        # test_can_access_child_relations_of_superclass
        fat_duck = McRestaurant(name = "The Fat Duck", serves_hot_dogs = false, reviews = [McReview(author = "Michael Winner", body = "Rubbish.")])
        @test 1 == count(fat_duck.reviews)
        @test first(fat_duck.reviews).author == "Michael Winner"
        @test fat_duck === get_queryset(fat_duck.reviews)[1].place
        save!(fat_duck)
        # ensure relations have been saved to the database
        fat_duck = get(objects(McRestaurant); id = fat_duck.id)
        @test 1 == count(fat_duck.reviews)
        @test first(fat_duck.reviews).author == "Michael Winner"
    end

    mc_block() do
        # test_can_only_commit_on_saved_parent
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        @test_throws Juango.IntegrityError commit!(beatles.members)
        save!(beatles)
        @test commit!(beatles.members) isa DeferringRelatedManager

        # test_integrity_error_with_none_pk
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        save!(beatles)
        beatles.pk = nothing
        @test_throws Juango.IntegrityError commit!(beatles.members)
        # this should work fine, as the object is saved as a new one
        save!(beatles)
        @test get(objects(McBand); pk = beatles.pk).name == "The Beatles"
    end

    # test_model_with_zero_pk: MySQL can't store 0 in an AUTO_INCREMENT key (it makes a new key instead), as Django
    # skips it there; elsewhere the members refer to band 0 before it's saved, so it runs in one transaction (the
    # foreign keys checked at its end, as Django's tests run in one)
    IS_MYSQL || mc_block() do
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        save!(beatles)
        atomic() do
            beatles.pk = 0
            commit!(beatles.members)
            save!(beatles)
        end
        @test get(objects(McBand); pk = 0).name == "The Beatles"
    end

    mc_block() do
        # test_save_with_update_fields
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")],
                         albums = [McAlbum(name = "Please Please Me", sort_order = 1), McAlbum(name = "With The Beatles", sort_order = 2),
                                   McAlbum(name = "Abbey Road", sort_order = 3)])
        save!(beatles)
        # modify both relations, but only commit the change to members
        clear!(beatles.members)
        clear!(beatles.albums)
        beatles.name = "The Rutles"
        save!(beatles; update_fields = [:name, :members])
        updated = get(objects(McBand); pk = beatles.pk)
        @test updated.name == "The Rutles"
        @test count(updated.members) == 0
        @test count(updated.albums) == 3
    end

    mc_block() do
        # test_queryset_filtering (the keys saved are 9001.., not 1..: on PostgreSQL a key given doesn't move the
        # table's sequence, so a later test's insert would take it)
        beatles = McBand(name = "The Beatles", members = [McBandMember(id = 9001, name = "John Lennon"), McBandMember(id = 9002, name = "Paul McCartney")])
        @test "Paul McCartney" == get(beatles.members; id = 9002).name
        @test "Paul McCartney" == get(beatles.members; id = "9002").name
        @test 1 == count(filter(beatles.members; name = "Paul McCartney"))
        # also filter on foreign fields that give a model instance rather than a simple value
        @test 2 == count(filter(beatles.members; band = beatles))
        # and the comparison doesn't treat all unsaved instances as identical
        rutles = McBand(name = "The Rutles")
        @test 0 == count(filter(beatles.members; band = rutles))
        # and the comparison must be on the instance's id where there is one, not by reference
        save!(beatles)
        add!(beatles.members, McBandMember(id = 9003, name = "George Harrison"))   # (so that it's not a database-backed queryset)
        also_beatles = get(objects(McBand); id = beatles.id)
        @test 3 == count(filter(beatles.members; band = also_beatles))
    end

    mc_block() do
        r = mc_restaurants()
        # test_queryset_filtering_on_models_with_inheritance
        john = McBandMember(name = "John Lennon", favourite_restaurant = r.strawberry)
        ringo = McBandMember(name = "Ringo Starr", favourite_restaurant = get(objects(McRestaurant); name = "The Yellow Submarine"))
        beatles = McBand(name = "The Beatles", members = [john, ringo])
        # queried instance is less specific
        @test collect(filter(beatles.members; favourite_restaurant = get(objects(McPlace); name = "Strawberry Fields"))) == [john]
        # queried instance is more specific
        @test collect(filter(beatles.members; favourite_restaurant = r.submarine)) == [ringo]
    end

    mc_block() do
        # test_queryset_exclude_filtering
        beatles = McBand(name = "The Beatles", members = [McBandMember(id = 1, name = "John Lennon"), McBandMember(id = 2, name = "Paul McCartney")])
        @test 1 == count(exclude(beatles.members; name = "Paul McCartney"))
        @test "John Lennon" == first(exclude(beatles.members; name = "Paul McCartney")).name
        @test 1 == count(exclude(beatles.members; name__exact = "Paul McCartney"))
        @test "John Lennon" == first(exclude(beatles.members; name__exact = "Paul McCartney")).name
        @test 1 == count(exclude(beatles.members; name__iexact = "paul mccartNEY"))
        @test "John Lennon" == first(exclude(beatles.members; name__iexact = "paul mccartNEY")).name
        @test 1 == count(exclude(beatles.members; name__lt = "M"))
        @test "Paul McCartney" == first(exclude(beatles.members; name__lt = "M")).name
        @test 1 == count(exclude(beatles.members; name__lt = "Paul McCartney"))
        @test "Paul McCartney" == first(exclude(beatles.members; name__lt = "Paul McCartney")).name
        @test 1 == count(exclude(beatles.members; name__lte = "John Lennon"))
        @test "Paul McCartney" == first(exclude(beatles.members; name__lte = "John Lennon")).name
        @test 1 == count(exclude(beatles.members; name__gt = "M"))
        @test "John Lennon" == first(exclude(beatles.members; name__gt = "M")).name
        @test 1 == count(exclude(beatles.members; name__gte = "Paul McCartney"))
        @test "John Lennon" == first(exclude(beatles.members; name__gte = "Paul McCartney")).name
        @test 1 == count(exclude(beatles.members; name__contains = "Cart"))
        @test "John Lennon" == first(exclude(beatles.members; name__contains = "Cart")).name
        @test 1 == count(exclude(beatles.members; name__icontains = "carT"))
        @test "John Lennon" == first(exclude(beatles.members; name__icontains = "carT")).name
        @test 1 == count(exclude(beatles.members; name__in = ["Paul McCartney", "Linda McCartney"]))
        @test "John Lennon" == exclude(beatles.members; name__in = ["Paul McCartney", "Linda McCartney"])[1].name
        @test 1 == count(exclude(beatles.members; name__startswith = "Paul"))
        @test "John Lennon" == first(exclude(beatles.members; name__startswith = "Paul")).name
        @test 1 == count(exclude(beatles.members; name__istartswith = "pauL"))
        @test "John Lennon" == first(exclude(beatles.members; name__istartswith = "pauL")).name
        @test 1 == count(exclude(beatles.members; name__endswith = "ney"))
        @test "John Lennon" == first(exclude(beatles.members; name__endswith = "ney")).name
        @test 1 == count(exclude(beatles.members; name__iendswith = "Ney"))
        @test "John Lennon" == first(exclude(beatles.members; name__iendswith = "Ney")).name

        # test_queryset_filter_with_nulls
        tmbg = McBand(name = "They Might Be Giants", albums = [McAlbum(name = "Flood", release_date = Date(1990, 1, 1)),
                                                               McAlbum(name = "John Henry", release_date = Date(1994, 7, 21)),
                                                               McAlbum(name = "Factory Showroom", release_date = Date(1996, 3, 30)),
                                                               McAlbum(name = "", release_date = nothing),
                                                               McAlbum(name = nothing, release_date = nothing)])
        @test get(tmbg.albums; name = "Flood").name == "Flood"
        @test get(tmbg.albums; name = "").name == ""
        @test get(tmbg.albums; name = nothing).name === nothing
        @test get(tmbg.albums; name__exact = "Flood").name == "Flood"
        @test get(tmbg.albums; name__exact = "").name == ""
        @test get(tmbg.albums; name__exact = nothing).name === nothing
        @test get(tmbg.albums; name__iexact = "flood").name == "Flood"
        @test get(tmbg.albums; name__iexact = "").name == ""
        @test get(tmbg.albums; name__iexact = nothing).name === nothing
        @test get(tmbg.albums; name__contains = "loo").name == "Flood"
        @test get(tmbg.albums; name__icontains = "LOO").name == "Flood"
        @test get(tmbg.albums; name__startswith = "Flo").name == "Flood"
        @test get(tmbg.albums; name__istartswith = "flO").name == "Flood"
        @test get(tmbg.albums; name__endswith = "ood").name == "Flood"
        @test get(tmbg.albums; name__iendswith = "Ood").name == "Flood"
        @test get(tmbg.albums; name__lt = "A").name == ""
        @test get(tmbg.albums; name__lte = "A").name == ""
        @test get(tmbg.albums; name__gt = "J").name == "John Henry"
        @test get(tmbg.albums; name__gte = "J").name == "John Henry"
        @test get(tmbg.albums; name__in = ["Flood", "Mink Car"]).name == "Flood"
        @test get(tmbg.albums; name__in = ["", "Mink Car"]).name == ""
        @test get(tmbg.albums; name__in = [nothing, "Mink Car"]).name === nothing
        @test count(filter(tmbg.albums; name__isnull = true)) == 1
        @test count(filter(tmbg.albums; name__isnull = false)) == 4
        @test get(tmbg.albums; name__regex = raw"l..d").name == "Flood"
        @test get(tmbg.albums; name__iregex = raw"f..o").name == "Flood"
    end

    mc_block() do
        # test_date_filters
        tmbg = McBand(name = "They Might Be Giants", albums = [McAlbum(name = "Flood", release_date = Date(1990, 1, 1)),
                                                               McAlbum(name = "John Henry", release_date = Date(1994, 7, 21)),
                                                               McAlbum(name = "Factory Showroom", release_date = Date(1996, 3, 30)),
                                                               McAlbum(name = "The Complete Dial-A-Song", release_date = nothing)])
        mklogs() = FakeQuerySet(McLog, [McLog(time = DateTime(1979, 7, 1, 1, 1, 1), data = "nobody died"),
                                        McLog(time = DateTime(1980, 2, 2, 2, 2, 2), data = "one person died"),
                                        McLog(time = nothing, data = "nothing happened")])
        logs = mklogs()
        @test get(tmbg.albums; release_date__range = (Date(1994, 1, 1), Date(1994, 12, 31))).name == "John Henry"
        @test get(logs; time__range = (DateTime(1980, 1, 1, 1, 1, 1), DateTime(1980, 12, 31, 23, 59, 59))).data == "one person died"
        @test get(logs; time__date = Date(1980, 2, 2)).data == "one person died"
        @test get(tmbg.albums; release_date__year = "1994").name == "John Henry"
        @test get(logs; time__year = 1980).data == "one person died"
        @test get(tmbg.albums; release_date__iso_year = "1994").name == "John Henry"
        @test get(logs; time__iso_year = 1980).data == "one person died"
        @test get(tmbg.albums; release_date__month = 7).name == "John Henry"
        @test get(logs; time__month = "2").data == "one person died"
        @test get(tmbg.albums; release_date__day = "21").name == "John Henry"
        @test get(logs; time__day = 2).data == "one person died"
        @test get(tmbg.albums; release_date__week = 29).name == "John Henry"
        @test get(logs; time__week = "5").data == "one person died"
        @test get(tmbg.albums; release_date__week_day = 5).name == "John Henry"
        @test get(logs; time__week_day = 7).data == "one person died"
        @test get(tmbg.albums; release_date__iso_week_day = 4).name == "John Henry"
        @test get(logs; time__iso_week_day = 6).data == "one person died"
        @test get(tmbg.albums; release_date__quarter = 3).name == "John Henry"
        @test get(logs; time__quarter = 1).data == "one person died"
        @test get(logs; time__time = Time(2, 2, 2)).data == "one person died"
        @test get(logs; time__hour = 2).data == "one person died"
        @test get(logs; time__minute = "2").data == "one person died"
        @test get(logs; time__second = 2).data == "one person died"

        # test_datetime_derivatives_with_values
        logs = mklogs()
        @test collect(values(get_queryset(logs), "time__date", "time__time")) ==
              [Dict(:time__date => Date(1979, 7, 1), :time__time => Time(1, 1, 1)), Dict(:time__date => Date(1980, 2, 2), :time__time => Time(2, 2, 2)),
               Dict(:time__date => nothing, :time__time => nothing)]
        parts = ("time__year", "time__iso_year", "time__month", "time__day", "time__hour", "time__minute", "time__second")
        @test collect(values(logs, parts...)) == [Dict(Symbol.(parts) .=> (1979, 1979, 7, 1, 1, 1, 1)), Dict(Symbol.(parts) .=> (1980, 1980, 2, 2, 2, 2, 2)),
                                                  Dict(Symbol.(parts) .=> nothing)]
        weeks = ("time__week", "time__week_day", "time__iso_week_day", "time__quarter")
        @test collect(values(logs, weeks...)) == [Dict(Symbol.(weeks) .=> (26, 1, 7, 3)), Dict(Symbol.(weeks) .=> (5, 7, 6, 1)), Dict(Symbol.(weeks) .=> nothing)]

        # test_datetime_derivatives_with_values_list
        @test collect(values_list(logs, "time__date", "time__time")) == [(Date(1979, 7, 1), Time(1, 1, 1)), (Date(1980, 2, 2), Time(2, 2, 2)), (nothing, nothing)]
        @test collect(values_list(logs, parts...)) == [(1979, 1979, 7, 1, 1, 1, 1), (1980, 1980, 2, 2, 2, 2, 2), ntuple(_ -> nothing, 7)]
        @test collect(values_list(logs, weeks...)) == [(26, 1, 7, 3), (5, 7, 6, 1), (nothing, nothing, nothing, nothing)]
    end

    mc_block() do
        r = mc_restaurants()
        mk() = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon", favourite_restaurant = r.strawberry),
                                                      McBandMember(name = "Ringo Starr", favourite_restaurant = r.submarine)])
        # test_queryset_filtering_accross_foreignkeys
        band = mk()
        john, ringo = get(band.members; name = "John Lennon"), get(band.members; name = "Ringo Starr")
        # over a single relationship, with the default (exact) lookup and another
        @test Tuple(filter(band.members; favourite_restaurant__name = "Strawberry Fields")) == (john,)
        @test Tuple(filter(band.members; favourite_restaurant__name = "The Yellow Submarine")) == (ringo,)
        @test Tuple(filter(band.members; favourite_restaurant__name__icontains = "straw")) == (john,)
        @test Tuple(filter(band.members; favourite_restaurant__name__icontains = "yello")) == (ringo,)
        # over 2 relationships
        @test Tuple(filter(band.members; favourite_restaurant__proprietor__name = "Gordon Ramsay")) == (john,)
        @test Tuple(filter(band.members; favourite_restaurant__proprietor__name = "Marco Pierre White")) == (ringo,)
        @test Tuple(filter(band.members; favourite_restaurant__proprietor__name__iexact = "gORDON rAMSAY")) == (john,)
        @test Tuple(filter(band.members; favourite_restaurant__proprietor__name__iexact = "mARCO pIERRE wHITE")) == (ringo,)
        # an exact proprietor comparison
        @test Tuple(filter(band.members; favourite_restaurant__proprietor = r.gordon)) == (john,)
        @test Tuple(filter(band.members; favourite_restaurant__proprietor = r.marco)) == (ringo,)

        # test_filtering_via_reverse_foreignkey
        band = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Ringo Starr")])
        @test Tuple(filter(band.members; band__name = "The Beatles")) == Tuple(get_queryset(band.members))
        @test Tuple(filter(band.members; band__name = "The Monkeys")) == ()

        # test_filtering_via_models_Q_objects
        band = mk()
        john, ringo = get(band.members; name = "John Lennon"), get(band.members; name = "Ringo Starr")
        @test Tuple(filter(band.members, Q(name = "John Lennon") | Q(favourite_restaurant__name = "The Yellow Submarine"))) == (john, ringo)
        @test Tuple(filter(band.members, Q(name = "John Lennon") & Q(favourite_restaurant__name = "Strawberry Fields"))) == (john,)
        @test Tuple(filter(band.members, Q(name = "John Lennon") & ~Q(favourite_restaurant__name = "The Yellow Submarine"))) == (john,)
        @test Tuple(filter(band.members, Q(name = "John Lennon") & ~Q(favourite_restaurant__name = "Strawberry Fields"))) == ()
        @test Tuple(filter(band.members, xor(Q(name = "John Lennon"), Q(favourite_restaurant__name = "The Yellow Submarine")))) == (john, ringo)

        # test_ordering_accross_foreignkeys
        band = mk()
        john, ringo = get(band.members; name = "John Lennon"), get(band.members; name = "Ringo Starr")
        @test Tuple(order_by(band.members, "favourite_restaurant__name")) == (john, ringo)
        @test Tuple(order_by(band.members, "-favourite_restaurant__name")) == (ringo, john)
        @test Tuple(order_by(band.members, "favourite_restaurant__proprietor__name")) == (john, ringo)
        @test Tuple(order_by(band.members, "-favourite_restaurant__proprietor__name")) == (ringo, john)

        # test_random_ordering
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = n) for n in ("John Lennon", "Paul McCartney", "George Harrison", "Ringo Starr")])
        got = collect(order_by(beatles.members, "?"))
        @test length(got) == 4 && Set(objectid.(got)) == Set(objectid(get(beatles.members; name = n)) for n in ("John Lennon", "Paul McCartney", "George Harrison", "Ringo Starr"))
    end

    mc_block() do
        # test_filtering_via_manytomany_raises_exception
        bay_window = create(McFeature; name = "Bay window", desirability = 6)
        underfloor_heating = create(McFeature; name = "Underfloor heading", desirability = 10)
        open_fire = create(McFeature; name = "Open fire", desirability = 3)
        log_burner = create(McFeature; name = "Log burner", desirability = 10)
        modern_living_room = create(McRoom; name = "Modern living room", features = [bay_window, underfloor_heating, log_burner])
        classic_living_room = create(McRoom; name = "Classic living room", features = [bay_window, open_fire])
        modern_house = create(McHouse; name = "Modern house", address = "1 Yellow Brick Road", main_room = modern_living_room)
        classic_house = create(McHouse; name = "Classic house", address = "3 Yellow Brick Road", main_room = classic_living_room)
        tenant = McPerson(name = "Alex", houses = [modern_house, classic_house])
        @test_throws ManyToManyTraversalError filter(tenant.houses; main_room__features__name = "Bay window")
    end

    mc_block() do
        # test_prefetch_related
        create(McBand; name = "The Beatles", members = [McBandMember(id = 9001, name = "John Lennon"), McBandMember(id = 9002, name = "Paul McCartney")])
        lists = nothing
        @test nq(() -> (lists = [collect(get_queryset(band.members)) for band in prefetch_related(objects(McBand), "members")])) == 2
        normal_lists = [collect(get_queryset(band.members)) for band in objects(McBand)]
        @test lists == normal_lists

        # test_prefetch_related_with_custom_queryset
        @test nq(() -> (lists = [collect(get_queryset(band.members))
                                 for band in prefetch_related(objects(McBand), Prefetch("members"; queryset = filter(objects(McBandMember); name__startswith = "Paul")))])) == 2
        normal_lists = [collect(filter(band.members; name__startswith = "Paul")) for band in objects(McBand)]
        @test lists == normal_lists
    end

    mc_block() do
        # test_order_by_with_multiple_fields
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", sort_order = 2), McAlbum(name = "With The Beatles", sort_order = 1),
                                                         McAlbum(name = "Abbey Road", sort_order = 2)])
        @test mc_names(order_by(beatles.albums, "sort_order", "name")) == ["With The Beatles", "Abbey Road", "Please Please Me"]
        @test mc_names(order_by(beatles.albums, "sort_order", "-name")) == ["With The Beatles", "Please Please Me", "Abbey Road"]

        # test_meta_ordering: without an order_by, Meta's ordering (sort_order)
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", sort_order = 2), McAlbum(name = "With The Beatles", sort_order = 1),
                                                         McAlbum(name = "Abbey Road", sort_order = 3)])
        @test mc_names(get_queryset(beatles.albums)) == ["With The Beatles", "Please Please Me", "Abbey Road"]

        # test_distinct_with_no_fields
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", sort_order = 1), McAlbum(name = "With The Beatles", sort_order = 2),
                                                         McAlbum(name = "Abbey Road", sort_order = 2)])
        @test mc_names(Juango.distinct(order_by(beatles.albums, "sort_order"))) == ["Please Please Me", "With The Beatles", "Abbey Road"]

        # test_distinct_with_fields
        @test mc_names(Juango.distinct(order_by(beatles.albums, "sort_order"), "sort_order")) == ["Please Please Me", "With The Beatles"]
        @test mc_names(Juango.distinct(order_by(beatles.albums, "sort_order"), "name")) == ["Please Please Me", "With The Beatles", "Abbey Road"]

        # test_none, test_none_is_chainable
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", sort_order = 1), McAlbum(name = "With The Beatles", sort_order = 2),
                                                         McAlbum(name = "Abbey Road", sort_order = 3)])
        @test isempty(collect(none(beatles.albums)))
        @test 0 == count(none(beatles.albums))
        @test isempty(collect(filter(none(beatles.albums); name = "Please Please Me")))
        @test isempty(collect(order_by(none(beatles.albums), "name")))
    end

    # test_parental_key_checks_clusterable_model (modelcluster.E001): not ported, any Juango model can be a cluster's
    # parent (there's no ClusterableModel). test_parental_key_checks_target_is_resolved_as_class (fields.E300): not
    # ported, Juango's own check (fields.E300) reports a relation to a model that isn't installed, ParentalKey's too.
    @testset "test_parental_key_checks_related_name_is_not_plus" begin
        f = ParentalKey(McBand; related_name = "+", on_delete = :CASCADE)
        f.name = :band
        errors = JuangoCMS.parental_key_field_issues(f)
        @test 1 == length(errors)
        @test errors[1].level === :error && errors[1].id == "modelcluster.E002"
        @test errors[1].msg == "related_name='+' is not allowed on ParentalKey fields"
        @test errors[1].hint == "Either change it to a valid name or remove it"
        @test isempty(JuangoCMS.parental_key_field_issues(ParentalKey(McBand; related_name = :instruments)))
    end
end

@testset "modelcluster: GetAllChildRelationsTest" begin
    # (no tagged_items: Juango's taggit has no ClusterTaggableManager)
    @test Set(r.name for r in child_relations(McRestaurant)) == Set([:reviews, :menu_items])
    @test Set(f.name for f in child_m2m_relations(McArticle)) == Set([:authors, :categories, :related_articles])
end

@testset "modelcluster: ParentalM2MTest" begin
    function setup()
        article = McArticle(title = "Test Title")
        author_1 = create(McAuthor; name = "Author 1")
        author_2 = create(McAuthor; name = "Author 2")
        article.authors = [author_1, author_2]
        category_1 = create(McCategory; name = "Category 1")
        category_2 = create(McCategory; name = "Category 2")
        article.categories = [category_1, category_2]
        (; article, author_1, author_2, category_1, category_2)
    end
    mc_block() do
        s = setup()
        # test_uninitialised_m2m_relation: an unsaved object's relation is an empty queryset
        new_article = McArticle(title = "Test title")
        @test isempty(collect(new_article.authors))
        @test count(new_article.authors) == 0
        # the manager has a 'model' pointing to the target model
        @test McAuthor === new_article.authors.model
    end
    mc_block() do
        s = setup()
        article = s.article
        # test_parentalm2mfield
        @test !exists(filter(objects(McArticle); title = "Test Title"))
        @test ["Author 1", "Author 2"] == mc_names(order_by(article.authors, "name"))
        @test count(article.authors) == 2
        @test McAuthor === article.authors.model
        author_3 = create(McAuthor; name = "Author 3")
        add!(article.authors, author_3)
        @test ["Author 1", "Author 2", "Author 3"] == mc_names(order_by(get_queryset(article.authors), "name"))
        @test count(article.authors) == 3
        remove!(article.authors, author_3)
        @test ["Author 1", "Author 2"] == mc_names(order_by(article.authors, "name"))
        @test count(article.authors) == 2
        clear!(article.authors)
        @test isempty(mc_names(order_by(article.authors, "name")))
        @test count(article.authors) == 0
        set!(article.authors, [s.author_2])
        @test count(article.authors) == 1
        @test ["Author 2"] == mc_names(order_by(article.authors, "name"))
        # saving to / restoring from the database
        article.authors = [s.author_1, s.author_2]
        save!(article)
        article = get(objects(McArticle); title = "Test Title")
        @test ["Author 1", "Author 2"] == mc_names(order_by(article.authors, "name"))
        @test count(article.authors) == 2
    end
    mc_block() do
        s = setup()
        # test_constructor
        article2 = McArticle(title = "Test article 2", authors = [s.author_1], categories = [s.category_2])
        @test ["Author 1"] == mc_names(order_by(article2.authors, "name"))
        @test count(article2.authors) == 1
    end
    mc_block() do
        s = setup()
        # test_ordering: the fake querysets keep the target model's ordering
        bela_bartok = create(McAuthor; name = "Bela Bartok")
        graham_greene = create(McAuthor; name = "Graham Greene")
        janis_joplin = create(McAuthor; name = "Janis Joplin")
        simon_sharma = create(McAuthor; name = "Simon Sharma")
        william_wordsworth = create(McAuthor; name = "William Wordsworth")
        article3 = McArticle(title = "Test article 3")
        article3.authors = [janis_joplin, william_wordsworth, bela_bartok, simon_sharma, graham_greene]
        @test collect(article3.authors) == [bela_bartok, graham_greene, janis_joplin, simon_sharma, william_wordsworth]
    end
    mc_block() do
        s = setup()
        article = s.article
        # test_save_m2m_with_update_fields
        save!(article)
        clear!(article.authors)
        clear!(article.categories)
        article.title = "Updated title"
        save!(article; update_fields = [:title, :authors])
        updated = get(objects(McArticle); pk = article.pk)
        @test updated.title == "Updated title"
        @test count(updated.authors) == 0
        @test count(updated.categories) == 2
    end
    mc_block() do
        s = setup()
        article = s.article
        # test_reverse_m2m_field: the unsaved article isn't on the reverse relation
        @test count(s.author_1.articles_by_author) == 0
        save!(article)
        @test count(s.author_1.articles_by_author) == 1
        @test get(s.author_1.articles_by_author) == article
        article_2 = McArticle(title = "Test Title 2")
        article_2.authors = [s.author_1]
        save!(article_2)
        @test count(s.author_1.articles_by_author) == 2
        @test collect(values_list(order_by(s.author_1.articles_by_author, "title"), "title"; flat = true)) == ["Test Title", "Test Title 2"]
        # test_value_from_object (Django's field API: the relation's objects here)
        @test Set(collect(article.authors)) == Set([s.author_1, s.author_2])
    end
end

@testset "modelcluster: ParentalManyToManyPrefetchTests" begin
    # (no explicit keys 0..9 for the authors: MySQL can't store 0 in an AUTO_INCREMENT key, and on PostgreSQL a key
    # given doesn't move the sequence)
    function setup()
        Juango.bulk_create([McAuthor(name = string(i)) for i in 0:9])
        authors = collect(objects(McAuthor))
        for i in 0:9
            article = McArticle(title = string(i))
            article.authors = authors
            save!(article)
        end
    end
    names_of(articles) = [a.name for article in articles for a in article.authors]
    mc_block() do
        setup()
        # test_prefetch_related
        names = prefetched = nothing
        @test nq(() -> (names = names_of(objects(McArticle)))) == 11
        @test nq(() -> (prefetched = names_of(prefetch_related(objects(McArticle), "authors")))) == 2
        @test names == prefetched
        # test_prefetch_related_with_custom_queryset
        @test nq(() -> (names = names_of(prefetch_related(objects(McArticle), Prefetch("authors"; queryset = filter(objects(McAuthor); name__lt = "5")))))) == 2
        @test length(names) == 50
        # test_prefetch_from_fake_queryset
        article = McArticle(title = "Article with related articles")
        article.related_articles = collect(objects(McArticle))
        @test nq(() -> (names = names_of(article.related_articles))) == 10
        @test nq(() -> (prefetched = names_of(prefetch_related(article.related_articles, "authors")))) == 1
        @test names == prefetched
    end
end

@testset "modelcluster: PrefetchRelatedTest" begin
    mc_block() do
        # test_fakequeryset_prefetch_related
        person1 = create(McPerson; name = "Joe")
        person2 = create(McPerson; name = "Mary")
        house1 = create(McHouse; name = "House 1", address = "123 Main St", owner = person1)
        room1_1 = create(McRoom; name = "Dining room")
        room1_2 = create(McRoom; name = "Lounge")
        room1_3 = create(McRoom; name = "Kitchen")
        house1.main_room = room1_1
        save!(house1)
        house2 = McHouse(name = "House 2", address = "45 Side St", owner = person1)
        room2_1 = create(McRoom; name = "Eating room")
        room2_2 = create(McRoom; name = "TV Room")
        room2_3 = create(McRoom; name = "Bathroom")
        house2.main_room = room2_1
        person1.houses = vcat(collect(objects(McHouse)), [house2])
        houses = get_queryset(person1.houses)
        @test nq(() -> prefetch_related(person1.houses, "main_room")) == 1
        main_rooms = nothing
        @test nq(() -> (main_rooms = [house.main_room for house in person1.houses])) == 0
        @test length(main_rooms) == 2
    end
    mc_block() do
        # test_prefetch_related_with_lookup
        restaurant1 = create(McRestaurant; name = "The Jolly Beaver")
        restaurant2 = create(McRestaurant; name = "The Prancing Rhino")
        dish1 = create(McDish; name = "Goodies")
        dish2 = create(McDish; name = "Baddies")
        wine1 = create(McWine; name = "Chateau1")
        wine2 = create(McWine; name = "Chateau2")
        menu_item1 = create(McMenuItem; restaurant = restaurant1, dish = dish1, recommended_wine = wine1, price = 1)
        menu_item2 = create(McMenuItem; restaurant = restaurant2, dish = dish2, recommended_wine = wine2, price = 10)
        query = collect(prefetch_related(order_by(objects(McRestaurant), "id"),
                                         Prefetch("menu_items"; queryset = select_related(only(objects(McMenuItem), :price, :recommended_wine), "recommended_wine"))))
        @test get_queryset(query[1].menu_items)[1] == menu_item1
        @test get_queryset(query[2].menu_items)[1] == menu_item2
    end
    mc_block() do
        # test_m2m_prefetch_related_with_lookup
        person1 = create(McPerson; name = "Joe")
        person2 = create(McPerson; name = "Mary")
        room = create(McRoom; name = "Dining room")
        house = create(McHouse; name = "House 1", address = "123 Main St", owner = person1, main_room = room)
        person1.houses = [house]
        save!(person1)
        query = collect(prefetch_related(order_by(objects(McPerson), "name"), Prefetch("houses"; queryset = objects(McHouse))))
        @test query[1] == person1
        @test count(query[1].houses) == 1
    end
end

@testset "modelcluster: FakeQuerySet in templates" begin
    beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
    @test tr("{% for m in band.members.all %}{{ m.name }};{% endfor %} {{ band.members.count }} {{ band.members.first.name }} {{ band.members.last.name }} {{ band.members.exists }}",
             Dict("band" => beatles)) == "John Lennon;Paul McCartney; 2 John Lennon Paul McCartney True"
    @test tr("{% for m in band.members %}{{ m.name }};{% endfor %}", Dict("band" => beatles)) == "John Lennon;Paul McCartney;"
end

# --- test_serialize.py ----------------------------------------------------------------------------------------------
# (serializable_data, from_serializable_data, to_json and from_json are serializable_data(obj),
# from_serializable_data(Model, data), to_cluster_json(obj) and from_cluster_json(Model, json) here)

@testset "modelcluster: SerializeTest" begin
    mc_block() do
        # test_serialize
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        expected = Dict("pk" => nothing, "albums" => Any[], "name" => "The Beatles",
                        "members" => Any[Dict("pk" => nothing, "name" => "John Lennon", "band" => nothing, "favourite_restaurant" => nothing),
                                         Dict("pk" => nothing, "name" => "Paul McCartney", "band" => nothing, "favourite_restaurant" => nothing)])
        @test expected == serializable_data(beatles)

        # test_serialize_m2m
        george_orwell = create(McAuthor; name = "George Orwell")
        charles_dickens = create(McAuthor; name = "Charles Dickens")
        article = McArticle(title = "Down and Out in Paris and London", authors = [george_orwell, charles_dickens])
        data = serializable_data(article)
        @test data["title"] == "Down and Out in Paris and London"
        @test george_orwell.pk in data["authors"]
        @test data["categories"] == []

        # test_serialize_json_with_dates
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")],
                         albums = [McAlbum(name = "Rubber Soul", release_date = Date(1965, 12, 3))])
        json = to_cluster_json(beatles)
        @test occursin("John Lennon", json)
        @test occursin("1965-12-03", json)
        unpacked = from_cluster_json(McBand, json)
        @test Date(1965, 12, 3) == get_queryset(unpacked.albums)[1].release_date

        # test_deserialize
        beatles = from_serializable_data(McBand, Dict("pk" => 9, "albums" => [], "name" => "The Beatles",
                                                      "members" => [Dict("pk" => nothing, "name" => "John Lennon", "band" => nothing),
                                                                    Dict("pk" => nothing, "name" => "Paul McCartney", "band" => nothing)]))
        @test 9 == beatles.id
        @test "The Beatles" == beatles.name
        @test 2 == count(beatles.members)
        @test McBandMember === typeof(get_queryset(beatles.members)[1])

        # test_deserialize_m2m
        authors = Dict(i => create(McAuthor; name = "Author $i") for i in 1:5)
        categories = Dict(i => create(McCategory; name = "Category $i") for i in 1:5)
        article = from_serializable_data(McArticle, Dict("pk" => 1, "title" => "Article Title 1", "authors" => [authors[1].pk, authors[2].pk],
                                                         "categories" => [categories[2].pk, categories[3].pk, categories[4].pk]))
        @test article.id == 1
        @test article.title == "Article Title 1"
        @test count(article.authors) == 2
        @test mc_names(order_by(article.authors, "name")) == ["Author 1", "Author 2"]
        @test count(article.categories) == 3

        # test_deserialize_json
        beatles = from_cluster_json(McBand, """{"pk": 9, "albums": [], "name": "The Beatles", "members": [{"pk": null, "name": "John Lennon", "band": null}, {"pk": null, "name": "Paul McCartney", "band": null}]}""")
        @test 9 == beatles.id
        @test "The Beatles" == beatles.name
        @test 2 == count(beatles.members)
        @test McBandMember === typeof(get_queryset(beatles.members)[1])

        # test_serialize_with_multi_table_inheritance
        fat_duck = McRestaurant(name = "The Fat Duck", serves_hot_dogs = false, reviews = [McReview(author = "Michael Winner", body = "Rubbish.")])
        data = Juango.JSON.parse(to_cluster_json(fat_duck))
        @test data["name"] == "The Fat Duck"
        @test data["serves_hot_dogs"] == false
        @test data["reviews"][1]["author"] == "Michael Winner"

        # test_deserialize_with_multi_table_inheritance
        fat_duck = from_cluster_json(McRestaurant, """{"pk": 42, "name": "The Fat Duck", "serves_hot_dogs": false, "reviews": [{"pk": null, "author": "Michael Winner", "body": "Rubbish."}]}""")
        @test fat_duck.id == 42
        @test fat_duck.name == "The Fat Duck"
        @test fat_duck.serves_hot_dogs == false
        @test get_queryset(fat_duck.reviews)[1].author == "Michael Winner"

        # test_deserialize_with_second_level_multi_table_inheritance (no restaurant_ptr_id, place_ptr_id: Juango's
        # multi-table children share the parent's id, with no pointer fields)
        oyster_club = from_cluster_json(McSeafoodRestaurant, """{"pk": 43, "name": "The Oyster Club"}""")
        @test oyster_club.id == 43
        @test oyster_club isa McSeafoodRestaurant
        @test oyster_club.name == "The Oyster Club"
    end

    mc_block() do
        # test_dangling_foreign_keys
        heston_blumenthal = create(McChef; name = "Heston Blumenthal")
        snail_ice_cream = create(McDish; name = "Snail ice cream")
        chateauneuf = create(McWine; name = "Chateauneuf-du-Pape 1979")
        fat_duck = McRestaurant(name = "The Fat Duck", proprietor = heston_blumenthal, serves_hot_dogs = false,
                                menu_items = [McMenuItem(dish = snail_ice_cream, price = "20.00", recommended_wine = chateauneuf)])
        json = to_cluster_json(fat_duck)
        fat_duck = from_cluster_json(McRestaurant, json)
        @test "Heston Blumenthal" == fat_duck.proprietor.name
        @test "Chateauneuf-du-Pape 1979" == get_queryset(fat_duck.menu_items)[1].recommended_wine.name
        delete!(heston_blumenthal)
        fat_duck = from_cluster_json(McRestaurant, json)
        # the deserialised record should recognise that the heston_blumenthal record is now missing
        @test nothing === fat_duck.proprietor
        @test "Chateauneuf-du-Pape 1979" == get_queryset(fat_duck.menu_items)[1].recommended_wine.name
        delete!(chateauneuf)        # oh dear, looks like we just drank the last bottle
        fat_duck = from_cluster_json(McRestaurant, json)
        # the deserialised record should now have a null recommended_wine field
        @test nothing === get_queryset(fat_duck.menu_items)[1].recommended_wine
        delete!(snail_ice_cream)    # NOM NOM NOM
        fat_duck = from_cluster_json(McRestaurant, json)
        # the menu item should now be dropped entirely (because the foreign key to Dish has on_delete = CASCADE)
        @test 0 == count(fat_duck.menu_items)
    end

    mc_block() do
        # test_deserialize_with_sort_order
        beatles = from_cluster_json(McBand, """{"pk": null, "albums": [{"pk": null, "name": "With The Beatles", "sort_order": 2}, {"pk": null, "name": "Please Please Me", "sort_order": 1}], "name": "The Beatles", "members": []}""")
        @test 2 == count(beatles.albums)
        # the albums are in order
        @test "Please Please Me" == get_queryset(beatles.albums)[1].name
        @test "With The Beatles" == get_queryset(beatles.albums)[2].name

        # test_deserialize_with_reversed_sort_order
        meta = Juango.modelmeta(McAlbum)
        meta.ordering = Any["-sort_order"]
        beatles = try
            from_cluster_json(McBand, """{"pk": null, "albums": [{"pk": null, "name": "Please Please Me", "sort_order": 1}, {"pk": null, "name": "With The Beatles", "sort_order": 2}], "name": "The Beatles", "members": []}""")
        finally
            meta.ordering = Any["sort_order"]
        end
        @test 2 == count(beatles.albums)
        @test "With The Beatles" == get_queryset(beatles.albums)[1].name
        @test "Please Please Me" == get_queryset(beatles.albums)[2].name

        # test_deserialize_with_multiple_sort_order
        meta.ordering = Any["sort_order", "name"]
        beatles = try
            from_cluster_json(McBand, """{"pk": null, "albums": [{"pk": 1, "name": "With The Beatles", "sort_order": 1}, {"pk": 2, "name": "Please Please Me", "sort_order": 1}, {"pk": 3, "name": "Please Please Me", "sort_order": 2}], "name": "The Beatles", "members": []}""")
        finally
            meta.ordering = Any["sort_order"]
        end
        @test 3 == count(beatles.albums)
        @test 2 == get_queryset(beatles.albums)[1].pk
        @test 1 == get_queryset(beatles.albums)[2].pk
        @test 3 == get_queryset(beatles.albums)[3].pk
    end

    # modelcluster's test settings: USE_TZ, in America/Chicago
    WAGTAIL_05_RELEASE_DATETIME = DateTime(2014, 8, 1, 11, 1, 42)
    mc_block(; USE_TZ = true, TIME_ZONE = "America/Chicago") do
        # test_serialise_with_naive_datetime: naive datetimes are saved as UTC
        log = McLog(time = WAGTAIL_05_RELEASE_DATETIME, data = "Wagtail 0.5 released")
        @test Juango.JSON.parse(to_cluster_json(log))["time"] == "2014-08-01T16:01:42Z"

        # test_serialise_with_aware_datetime: aware datetimes are converted to UTC
        one_hour_west = Juango.fixed_timezone(-60)
        local_time = Juango.make_aware(WAGTAIL_05_RELEASE_DATETIME, one_hour_west)
        log = McLog(time = local_time, data = "Wagtail 0.5 released")
        @test Juango.JSON.parse(to_cluster_json(log))["time"] == "2014-08-01T12:01:42Z"

        # test_deserialise_with_utc_datetime: a datetime saved as UTC comes back in the default time zone
        log = from_cluster_json(McLog, """{"data": "Wagtail 0.5 released", "time": "2014-08-01T16:01:42Z", "pk": null}""")
        expected = Juango.make_aware(WAGTAIL_05_RELEASE_DATETIME, Juango.default_timezone())
        @test log.time == expected
        @test log.time.timezone == expected.timezone

        # test_deserialise_with_local_datetime: a datetime without a time zone is a local time
        log = from_cluster_json(McLog, """{"data": "Wagtail 0.5 released", "time": "2014-08-01T11:01:42", "pk": null}""")
        @test log.time == expected
        @test log.time.timezone == expected.timezone

        # test_serialise_with_null_datetime, test_deserialise_with_null_datetime
        log = McLog(time = nothing, data = "Someone scanned a QR code")
        @test Juango.JSON.parse(to_cluster_json(log))["time"] === nothing
        log = from_cluster_json(McLog, """{"data": "Someone scanned a QR code", "time": null, "pk": null}""")
        @test log.time === nothing
    end

    mc_block() do
        # test_serialise_saves_file_fields
        doc = McDocument(title = "Hello")
        doc.file = UploadedFile("hello.txt", Vector{UInt8}("Hello world"))
        new_doc = from_cluster_json(McDocument, to_cluster_json(doc))
        @test read(new_doc.file) == Vector{UInt8}("Hello world")
    end

    mc_block() do
        # test_ignored_relations
        george_orwell = create(McAuthor; name = "George Orwell")
        charles_dickens = create(McAuthor; name = "Charles Dickens")
        rel_article = McArticle(title = "Round and round wherever", authors = [george_orwell])
        article = McArticle(title = "Down and Out in Paris and London", authors = [george_orwell, charles_dickens],
                            related_articles = [rel_article], view_count = 123)
        data = serializable_data(article)
        # related_articles and view_count aren't serialized (serialize = false, no_serialize)
        @test !haskey(data, "related_articles")
        @test !haskey(data, "view_count")
        save!(rel_article)
        save!(article)
        restored = from_cluster_json(McArticle, to_cluster_json(article))
        save!(restored)
        restored = get(objects(McArticle); pk = restored.pk)
        # related_articles and view_count haven't been touched
        @test rel_article in get_queryset(restored.related_articles)
    end
end

# --- test_copy_child_relations.py, test_copy_cluster.py -------------------------------------------------------------

@testset "modelcluster: TestCopyChildRelations" begin
    members_rel, albums_rel = mc_band_rel(McBandMember), mc_band_rel(McAlbum)
    mkbeatles() = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
    mc_block() do
        # test_copy_child_relations_between_unsaved_objects
        beatles = mkbeatles()
        clone = McBand(name = "The Beatles 2020 comeback")
        map = copy_child_relation(beatles, "members", clone)
        new_john, new_paul = get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney")
        @test new_john.pk === nothing && new_paul.pk === nothing
        @test new_john.band === clone && new_paul.band === clone
        # as the source is unsaved, both members are in a list under the key nothing
        @test map == Dict((members_rel, nothing) => [new_john, new_paul])
    end
    mc_block() do
        # test_copy_child_relations_from_saved_to_unsaved_object
        beatles = mkbeatles()
        save!(beatles)
        john, paul = get(beatles.members; name = "John Lennon"), get(beatles.members; name = "Paul McCartney")
        clone = McBand(name = "The Beatles 2020 comeback")
        map = copy_child_relation(beatles, "members", clone)
        new_john, new_paul = get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney")
        @test new_john.pk === nothing && new_paul.pk === nothing
        @test new_john.band === clone && new_paul.band === clone
        @test map == Dict((members_rel, john.pk) => new_john, (members_rel, paul.pk) => new_paul)
    end
    mc_block() do
        # test_copy_child_relations_from_saved_and_unsaved_to_unsaved_object
        beatles = mkbeatles()
        save!(beatles)
        john, paul = get(beatles.members; name = "John Lennon"), get(beatles.members; name = "Paul McCartney")
        add!(beatles.members, McBandMember(name = "George Harrison"))
        add!(beatles.members, McBandMember(name = "Ringo Starr"))
        clone = McBand(name = "The Beatles 2020 comeback")
        map = copy_child_relation(beatles, "members", clone)
        new = Dict(n => get(clone.members; name = n) for n in ("John Lennon", "Paul McCartney", "George Harrison", "Ringo Starr"))
        @test all(x -> x.pk === nothing && x.band === clone, values(new))
        @test map == Dict((members_rel, john.pk) => new["John Lennon"], (members_rel, paul.pk) => new["Paul McCartney"],
                          (members_rel, nothing) => [new["George Harrison"], new["Ringo Starr"]])
    end
    mc_block() do
        # test_copy_child_relations_from_unsaved_to_saved_object: not committed
        beatles = mkbeatles()
        clone = McBand(name = "The Beatles 2020 comeback")
        save!(clone)
        map = copy_child_relation(beatles, "members", clone)
        new_john, new_paul = get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney")
        @test new_john.pk === nothing && new_paul.pk === nothing
        @test new_john.band === clone && new_paul.band === clone
        @test map == Dict((members_rel, nothing) => [new_john, new_paul])
        # saving the clone gives the objects in the map their keys
        save!(clone)
        @test map[(members_rel, nothing)][1].pk !== nothing
        @test map[(members_rel, nothing)][2].pk !== nothing
    end
    mc_block() do
        # test_copy_child_relations_between_saved_objects: not committed either
        beatles = mkbeatles()
        save!(beatles)
        john, paul = get(beatles.members; name = "John Lennon"), get(beatles.members; name = "Paul McCartney")
        clone = McBand(name = "The Beatles 2020 comeback")
        save!(clone)
        map = copy_child_relation(beatles, "members", clone)
        new_john, new_paul = get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney")
        @test new_john.pk === nothing && new_paul.pk === nothing
        @test new_john.band == clone && new_paul.band == clone
        @test map == Dict((members_rel, john.pk) => new_john, (members_rel, paul.pk) => new_paul)
    end
    mc_block() do
        # test_overwrites_existing_child_relations
        beatles = mkbeatles()
        save!(beatles)
        clone = McBand(name = "The Beatles 2020 comeback")
        add!(clone.members, McBandMember(name = "Julian Lennon"))
        save!(clone)
        @test exists(filter(clone.members; name = "Julian Lennon"))
        copy_child_relation(beatles, "members", clone)
        @test !exists(filter(clone.members; name = "Julian Lennon"))
    end
    mc_block() do
        # test_commit
        beatles = mkbeatles()
        save!(beatles)
        john, paul = get(beatles.members; name = "John Lennon"), get(beatles.members; name = "Paul McCartney")
        clone = McBand(name = "The Beatles 2020 comeback")
        save!(clone)
        map = copy_child_relation(beatles, "members", clone; commit = true)
        new_john, new_paul = get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney")
        @test new_john.pk !== nothing && new_paul.pk !== nothing
        @test new_john.band == clone && new_paul.band == clone
        @test map == Dict((members_rel, john.pk) => new_john, (members_rel, paul.pk) => new_paul)
    end
    mc_block() do
        # test_commit_to_unsaved
        beatles = mkbeatles()
        save!(beatles)
        clone = McBand(name = "The Beatles 2020 comeback")
        @test_throws Juango.IntegrityError copy_child_relation(beatles, "members", clone; commit = true)
    end
    mc_block() do
        # test_append
        beatles = mkbeatles()
        save!(beatles)
        john, paul = get(beatles.members; name = "John Lennon"), get(beatles.members; name = "Paul McCartney")
        clone = McBand(name = "The Beatles 2020 comeback")
        add!(clone.members, McBandMember(name = "Julian Lennon"))
        save!(clone)
        @test exists(filter(clone.members; name = "Julian Lennon"))
        map = copy_child_relation(beatles, "members", clone; append = true)
        @test exists(filter(clone.members; name = "Julian Lennon"))
        new_john, new_paul = get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney")
        @test new_john.pk === nothing && new_paul.pk === nothing
        @test new_john.band == clone && new_paul.band == clone
        @test map == Dict((members_rel, john.pk) => new_john, (members_rel, paul.pk) => new_paul)
    end
    mc_block() do
        # test_copy_child_relation_recursive
        beatles = mkbeatles()
        old_album = McAlbum(name = "Please Please Me", songs = [McSong(name = "I Saw Her Standing There"), McSong(name = "Love Me Do")])
        beatles.albums = [old_album]
        save!(beatles)
        clone = McBand(name = "The Beatles 2020 comeback")
        copy_child_relation(beatles, "albums", clone)
        save!(clone)
        new_album = get(clone.albums; name = "Please Please Me")
        new_song_1 = get(new_album.songs; name = "I Saw Her Standing There")
        old_song_1 = get(old_album.songs; name = "I Saw Her Standing There")
        @test old_song_1.pk != new_song_1.pk
    end
end

@testset "modelcluster: TestCopyAllChildRelations" begin
    members_rel, albums_rel = mc_band_rel(McBandMember), mc_band_rel(McAlbum)
    mkbeatles() = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")],
                         albums = [McAlbum(name = "Please Please Me", sort_order = 1), McAlbum(name = "With The Beatles", sort_order = 2),
                                   McAlbum(name = "Abbey Road", sort_order = 3)])
    news(clone) = (get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney"),
                   get(clone.albums; sort_order = 1), get(clone.albums; sort_order = 2), get(clone.albums; sort_order = 3))
    olds(b) = (get(b.members; name = "John Lennon"), get(b.members; name = "Paul McCartney"),
               get(b.albums; sort_order = 1), get(b.albums; sort_order = 2), get(b.albums; sort_order = 3))
    mc_block() do
        # test_copy_all_child_relations_unsaved
        beatles = mkbeatles()
        clone = McBand(name = "The Beatles 2020 comeback")
        map = copy_all_child_relations(beatles, clone)
        j, p, a1, a2, a3 = news(clone)
        @test map == Dict((members_rel, nothing) => [j, p], (albums_rel, nothing) => [a1, a2, a3])
    end
    mc_block() do
        # test_copy_all_child_relations_saved
        beatles = mkbeatles()
        save!(beatles)
        oj, op, o1, o2, o3 = olds(beatles)
        clone = McBand(name = "The Beatles 2020 comeback")
        map = copy_all_child_relations(beatles, clone)
        j, p, a1, a2, a3 = news(clone)
        @test map == Dict((members_rel, oj.pk) => j, (members_rel, op.pk) => p, (albums_rel, o1.pk) => a1, (albums_rel, o2.pk) => a2,
                          (albums_rel, o3.pk) => a3)
    end
    mc_block() do
        # test_exclude
        beatles = mkbeatles()
        clone = McBand(name = "The Beatles 2020 comeback")
        map = copy_all_child_relations(beatles, clone; exclude = ["albums"])
        j, p = get(clone.members; name = "John Lennon"), get(clone.members; name = "Paul McCartney")
        @test !exists(clone.albums)
        @test map == Dict((members_rel, nothing) => [j, p])
    end
    mc_block() do
        # test_overwrites_existing_child_relations
        beatles = mkbeatles()
        clone = McBand(name = "The Beatles 2020 comeback")
        add!(clone.members, McBandMember(name = "Julian Lennon"))
        @test exists(filter(clone.members; name = "Julian Lennon"))
        map = copy_all_child_relations(beatles, clone)
        @test !exists(filter(clone.members; name = "Julian Lennon"))
        j, p, a1, a2, a3 = news(clone)
        @test j.pk === nothing && p.pk === nothing
        @test j.band === clone && p.band === clone
        @test map == Dict((members_rel, nothing) => [j, p], (albums_rel, nothing) => [a1, a2, a3])
    end
    mc_block() do
        # test_commit
        beatles = mkbeatles()
        save!(beatles)
        oj, op, o1, o2, o3 = olds(beatles)
        clone = McBand(name = "The Beatles 2020 comeback")
        save!(clone)
        map = copy_all_child_relations(beatles, clone; commit = true)
        j, p, a1, a2, a3 = news(clone)
        @test all(x -> x.pk !== nothing && x.band == clone, (j, p, a1, a2, a3))
        @test map == Dict((members_rel, oj.pk) => j, (members_rel, op.pk) => p, (albums_rel, o1.pk) => a1, (albums_rel, o2.pk) => a2,
                          (albums_rel, o3.pk) => a3)
    end
    mc_block() do
        # test_commit_to_unsaved
        beatles = mkbeatles()
        save!(beatles)
        clone = McBand(name = "The Beatles 2020 comeback")
        @test_throws Juango.IntegrityError copy_all_child_relations(beatles, clone; commit = true)
    end
    mc_block() do
        # test_append
        beatles = mkbeatles()
        clone = McBand(name = "The Beatles 2020 comeback")
        add!(clone.members, McBandMember(name = "Julian Lennon"))
        @test exists(filter(clone.members; name = "Julian Lennon"))
        map = copy_all_child_relations(beatles, clone; append = true)
        @test exists(filter(clone.members; name = "Julian Lennon"))
        j, p, a1, a2, a3 = news(clone)
        @test j.pk === nothing && p.pk === nothing
        @test j.band === clone && p.band === clone
        @test map == Dict((members_rel, nothing) => [j, p], (albums_rel, nothing) => [a1, a2, a3])
    end
    mc_block() do
        # test_copy_all_child_relations_recursive
        beatles = mkbeatles()
        old_album = get(beatles.albums; name = "Please Please Me")
        old_album.songs = [McSong(name = "I Saw Her Standing There"), McSong(name = "Love Me Do")]
        save!(beatles)
        clone = McBand(name = "The Beatles 2020 comeback")
        copy_all_child_relations(beatles, clone)
        save!(clone)
        new_album = get(clone.albums; name = "Please Please Me")
        @test get(old_album.songs; name = "I Saw Her Standing There").pk != get(new_album.songs; name = "I Saw Her Standing There").pk
    end
end

@testset "modelcluster: TestCopyCluster" begin
    members_rel = mc_band_rel(McBandMember)
    mc_block() do
        # test_can_create_cluster
        beatles = McBand(name = "The Beatles")
        @test 0 == count(beatles.members)
        beatles.members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")]
        save!(beatles)
        beatles_copy, map = copy_cluster(beatles)
        # the copy is unsaved
        @test beatles_copy.pk === nothing
        save!(beatles_copy)
        # both have the same content
        @test beatles.name == beatles_copy.name
        @test mc_names(beatles.members) == mc_names(beatles_copy.members)
        # the content has been copied
        @test beatles.pk != beatles_copy.pk
        @test [m.pk for m in beatles.members] != [m.pk for m in beatles_copy.members]
        old_john, old_paul = get(beatles.members; name = "John Lennon"), get(beatles.members; name = "Paul McCartney")
        new_john, new_paul = get(beatles_copy.members; name = "John Lennon"), get(beatles_copy.members; name = "Paul McCartney")
        @test map == Dict((members_rel, old_john.pk) => new_john, (members_rel, old_paul.pk) => new_paul)
    end
    mc_block() do
        # test_copies_parental_many_to_many_fields
        article = McArticle(title = "Test Title")
        author_1 = create(McAuthor; name = "Author 1")
        author_2 = create(McAuthor; name = "Author 2")
        article.authors = [author_1, author_2]
        category_1 = create(McCategory; name = "Category 1")
        category_2 = create(McCategory; name = "Category 2")
        article.categories = [category_1, category_2]
        save!(article)
        article_copy, map = copy_cluster(article)
        @test article_copy.pk === nothing
        save!(article_copy)
        @test article.title == article_copy.title
        @test mc_names(article.authors) == mc_names(article_copy.authors)
        @test mc_names(article.categories) == mc_names(article_copy.categories)
        @test article.pk != article_copy.pk
        # (a ParentalManyToManyField's links aren't child objects: not in the map)
        @test map == Dict()
    end
    mc_block() do
        # test_copy_cluster_recursive
        old_album = McAlbum(name = "Please Please Me", songs = [McSong(name = "I Saw Her Standing There"), McSong(name = "Love Me Do")])
        beatles = McBand(name = "The Beatles", albums = [old_album])
        save!(beatles)
        clone, map = copy_cluster(beatles)
        new_album = get(clone.albums; name = "Please Please Me")
        @test get(old_album.songs; name = "I Saw Her Standing There").pk != get(new_album.songs; name = "I Saw Her Standing There").pk
    end
end

# --- test_fixture_loading.py (the fixture's keys are 9001..: see test_queryset_filtering) ------------------------

const MC_FIXTURE = """[
  {"model": "clustertests.mchouse", "pk": 9001, "fields": {"name": "Weekend home", "address": "1 Homely Drive, Hometown", "owner": null, "main_room": null}},
  {"model": "clustertests.mchouse", "pk": 9002, "fields": {"name": "Midweek home", "address": "1 Business Park, Worktown", "owner": null, "main_room": null}},
  {"model": "clustertests.mcperson", "pk": 9001, "fields": {"name": "Mr Two Houses", "houses": [9001, 9002]}}
]"""

@testset "modelcluster: TestLoadsParentalManyToManyToOrderedModel" begin
    mc_block() do
        # test_data_loads_from_fixture: the fixture loads, and sets the relation
        for d in Juango.serial_items(:json, MC_FIXTURE)
            save!(Juango.deserialize_one(d))
        end
        person = get(objects(McPerson); id = 9001)
        @test collect(values_list(person.houses, "id"; flat = true)) == [9001, 9002]
    end
end

# --- test_cluster_form.py ----------------------------------------------------------------------------------------
# (a ClusterForm subclass's Meta is clusterform_factory's options; formsets' rows are cf.formsets[name].forms, and a row's
# own formsets row.formsets. Django's CheckboxInput takes any value but "false" for a ticked box ("members-0-DELETE":
# "members-0-DELETE"); Juango's formsets take "on", "true", "1" or "yes", so the data says "on")

mc_html_has(html, s) = occursin(s, html isa SafeString ? html.s : string(html))
"modelcluster's tests' BandForm: Meta(model = Band, fields = [\"name\"], formsets = [\"members\", \"albums\"])."
mc_band_form(; kw...) = clusterform_factory(McBand; fields = [:name], formsets = [:members, :albums], kw...)

@testset "modelcluster: ClusterFormTest" begin
    mc_block() do
        # test_cluster_form_with_no_formsets
        BandForm = clusterform_factory(McBand; fields = [:name])
        @test isempty(BandForm.formsets)
        beatles = McBand(name = "The Beatles")
        form = BandForm(; instance = beatles)
        html = as_p(form)
        @test html isa SafeString
        @test mc_html_has(html, "<label for=\"id_name\">Name:</label>")
        @test !mc_html_has(html, "<label for=\"id_albums-0-name\">Name:</label>")

        # test_cluster_form
        BandForm = mc_band_form()
        @test !isempty(BandForm.formsets)
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        form = BandForm(; instance = beatles)
        @test 5 == length(form.formsets["members"].forms)
        html = as_p(form)
        @test html isa SafeString
        @test mc_html_has(html, "<label for=\"id_name\">Name:</label>")
        @test mc_html_has(html, "<label for=\"id_albums-0-name\">Name:</label>")

        # test_empty_cluster_form
        form = BandForm()
        @test 3 == length(form.formsets["members"].forms)
    end

    mc_block() do
        # test_incoming_form_data
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "George Harrison")])
        form = mc_band_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 4, "members-INITIAL_FORMS" => 1, "members-MAX_NUM_FORMS" => 1000,
                                   "members-0-name" => "George Harrison", "members-0-DELETE" => "on", "members-0-id" => "",
                                   "members-1-name" => "John Lennon", "members-1-id" => "", "members-2-name" => "Paul McCartney", "members-2-id" => "",
                                   "members-3-name" => "", "members-3-id" => "",
                                   "albums-TOTAL_FORMS" => 0, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000); instance = beatles)
        @test is_valid(form)
        result = save!(form; commit = false)
        @test result === beatles
        @test 2 == count(beatles.members)
        @test "John Lennon" == get_queryset(beatles.members)[1].name
        # not in the database yet
        @test !exists(filter(objects(McBandMember); name = "John Lennon"))
        save!(beatles)
        @test exists(filter(objects(McBand); name = "The Beatles"))
        @test exists(filter(objects(McBandMember); name = "John Lennon"))
    end

    mc_block() do
        # test_update_instance_with_unsaved_data: children of a draft that were never saved, both on the instance and in
        # the data, aren't saved twice (wagtail#13332)
        BandForm = clusterform_factory(McBand; fields = [:name], formsets = [:members])
        john = McBandMember(name = "John Lennon")
        beatles = McBand(name = "The Beatles", members = [john])
        save!(beatles)
        paul = McBandMember(name = "Paul McCartney")
        add!(beatles.members, paul)
        form = BandForm(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 3, "members-INITIAL_FORMS" => 1, "members-MAX_NUM_FORMS" => 1000,
                             "members-0-name" => "John Lennon", "members-0-id" => john.id, "members-1-name" => "Paul McCartney", "members-1-id" => "",
                             "members-2-name" => "George Harrison", "members-2-id" => ""); instance = beatles)
        @test is_valid(form)
        result = save!(form)
        @test count(result.members) == 3
        @test collect(order_by(values_list(result.members, "name"; flat = true), "name")) == ["George Harrison", "John Lennon", "Paul McCartney"]
    end

    mc_block() do
        # test_explicit_formset_list
        BandForm = clusterform_factory(McBand; formsets = (:members,), fields = [:name])
        form = BandForm()
        @test get(form.formsets, "members", nothing) !== nothing
        @test get(form.formsets, "albums", nothing) === nothing
        @test mc_html_has(as_p(form), "members")
        @test !mc_html_has(as_p(form), "albums")

        # test_excluded_formset_list
        BandForm = clusterform_factory(McBand; exclude_formsets = (:albums,), fields = [:name])
        form = BandForm()
        @test get(form.formsets, "members", nothing) !== nothing
        @test get(form.formsets, "albums", nothing) === nothing
        @test mc_html_has(as_p(form), "members")
        @test !mc_html_has(as_p(form), "albums")

        # test_widget_overrides
        BandForm = mc_band_form(; widgets = Dict(:name => :textarea, :members => Dict(:name => :textarea)))
        form = BandForm()
        @test form["name"].field.widget === :textarea
        @test form.formsets["members"].forms[1]["name"].field.widget === :textarea

        # test_explicit_formset_dict
        BandForm = clusterform_factory(McBand; formsets = Dict(:albums => Dict(:fields => [:name], :widgets => Dict(:name => :textarea))), fields = [:name])
        form = BandForm()
        @test get(form.formsets, "albums", nothing) !== nothing
        @test get(form.formsets, "members", nothing) === nothing
        @test mc_html_has(as_p(form), "albums")
        @test !mc_html_has(as_p(form), "members")
        row = form.formsets["albums"].forms[1]
        @test any(f -> f.name === :name, row.form.fields)
        @test !any(f -> f.name === :release_date, row.form.fields)
        @test row["name"].field.widget === :textarea

        # test_without_kwarg_inheritance: by default, keywords given to the ClusterForm don't reach its rows
        BandForm = clusterform_factory(McBand; formsets = Dict(:members => Dict(:fields => [:name])), fields = [:name])
        html = as_p(BandForm(; label_suffix = "!!!:"))
        @test mc_html_has(html, "<label for=\"id_name\">Name!!!:</label>")
        @test !mc_html_has(html, "<label for=\"id_members-0-name\">Name!!!:</label>")

        # test_with_kwarg_inheritance: inherit_kwargs passes them on
        BandForm = clusterform_factory(McBand; formsets = Dict(:members => Dict(:fields => [:name], :inherit_kwargs => [:label_suffix])), fields = [:name])
        html = as_p(BandForm(; label_suffix = "!!!:"))
        @test mc_html_has(html, "<label for=\"id_name\">Name!!!:</label>")
        @test mc_html_has(html, "<label for=\"id_members-0-name\">Name!!!:</label>")
        # and the form still works without a label_suffix
        html = as_p(BandForm())
        @test mc_html_has(html, "<label for=\"id_name\">Name:</label>")
        @test mc_html_has(html, "<label for=\"id_members-0-name\">Name:</label>")

        # test_custom_formset_form
        AlbumForm = clusterform_factory(nothing)
        BandForm = clusterform_factory(McBand; formsets = Dict(:albums => Dict(:fields => [:name], :form => AlbumForm)), fields = [:name])
        form = BandForm()
        @test cluster_form_isa(form.formsets["albums"].forms[1], AlbumForm)
        @test !cluster_form_isa(form.formsets["albums"].forms[1], BandForm)
    end

    mc_block() do
        # test_alternative_formset_name: a formset_name other than the relation's
        BandForm = clusterform_factory(McBand; formsets = Dict(:albums => Dict(:fields => [:name], :formset_name => "records")), fields = [:name])
        form = BandForm(Dict("name" => "The Beatles", "records-TOTAL_FORMS" => 1, "records-INITIAL_FORMS" => 0, "records-MAX_NUM_FORMS" => 1000,
                             "records-0-name" => "Please Please Me", "records-0-id" => ""))
        @test is_valid(form)
        result = save!(form; commit = false)
        @test first(result.albums).name == "Please Please Me"

        # test_formfield_callback (a particularly stupid one that makes every field a textarea), given to the rows too
        ffc(f) = (f.widget = :textarea; f)
        form = mc_band_form(; formfield_callback = ffc)()
        @test form["name"].field.widget === :textarea
        @test form.formsets["members"].forms[1]["name"].field.widget === :textarea
    end

    mc_block() do
        # test_saved_items
        john = McBandMember(name = "John Lennon")
        paul = McBandMember(name = "Paul McCartney")
        beatles = McBand(name = "The Beatles", members = [john, paul])
        save!(beatles)
        @test john.id !== nothing && paul.id !== nothing
        data = Dict("name" => "The New Beatles", "members-TOTAL_FORMS" => 4, "members-INITIAL_FORMS" => 2, "members-MAX_NUM_FORMS" => 1000,
                    "members-0-name" => john.name, "members-0-DELETE" => "on", "members-0-id" => john.id,
                    "members-1-name" => paul.name, "members-1-id" => paul.id, "members-2-name" => "George Harrison", "members-2-id" => "",
                    "members-3-name" => "", "members-3-id" => "",
                    "albums-TOTAL_FORMS" => 0, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000)
        form = mc_band_form()(data; instance = beatles)
        @test is_valid(form)
        save!(form)
        new_beatles = get(objects(McBand); id = beatles.id)
        @test "The New Beatles" == new_beatles.name
        @test exists(filter(objects(McBandMember); name = "George Harrison"))
        @test !exists(filter(objects(McBandMember); name = "John Lennon"))
    end

    mc_block() do
        # test_cannot_omit_explicit_formset_from_submission: a formset missing from the data is a validation error
        john, paul = McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")
        beatles = McBand(name = "The Beatles", members = [john, paul], albums = [McAlbum(name = "Abbey Road")])
        save!(beatles)
        form = mc_band_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 3, "members-INITIAL_FORMS" => 2, "members-MAX_NUM_FORMS" => 1000,
                                   "members-0-name" => john.name, "members-0-DELETE" => "on", "members-0-id" => john.id,
                                   "members-1-name" => paul.name, "members-1-id" => paul.id, "members-2-name" => "George Harrison",
                                   "members-2-id" => ""); instance = beatles)
        @test !is_valid(form)
    end

    mc_block() do
        # test_saved_items_with_non_db_relation
        john, paul = McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")
        beatles = McBand(name = "The Beatles", members = [john, paul])
        save!(beatles)
        # pack and unpack the record, so that the relation isn't backed by the database
        new_beatles = from_cluster_json(McBand, to_cluster_json(beatles))
        form = mc_band_form()(Dict("name" => "The New Beatles", "members-TOTAL_FORMS" => 4, "members-INITIAL_FORMS" => 2, "members-MAX_NUM_FORMS" => 1000,
                                   "members-0-name" => john.name, "members-0-DELETE" => "on", "members-0-id" => john.id,
                                   "members-1-name" => paul.name, "members-1-id" => paul.id, "members-2-name" => "George Harrison",
                                   "members-2-id" => "", "members-3-name" => "", "members-3-id" => "",
                                   "albums-TOTAL_FORMS" => 0, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000); instance = new_beatles)
        @test is_valid(form)
        save!(form)
        @test "The New Beatles" == get(objects(McBand); id = beatles.id).name
        @test exists(filter(objects(McBandMember); name = "George Harrison"))
        @test !exists(filter(objects(McBandMember); name = "John Lennon"))
    end

    mc_block() do
        # test_creation
        form = mc_band_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 4, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                   "members-0-name" => "John Lennon", "members-0-id" => "", "members-1-name" => "Paul McCartney", "members-1-id" => "",
                                   "members-2-name" => "Pete Best", "members-2-DELETE" => "on", "members-2-id" => "",
                                   "members-3-name" => "", "members-3-id" => "",
                                   "albums-TOTAL_FORMS" => 0, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000))
        @test is_valid(form)
        beatles = save!(form)
        @test beatles.id !== nothing
        @test "The Beatles" == beatles.name
        @test "The Beatles" == get(objects(McBand); id = beatles.id).name
        @test 2 == count(beatles.members)
        @test exists(filter(objects(McBandMember); name = "John Lennon"))
        @test !exists(filter(objects(McBandMember); name = "Pete Best"))

        # test_sort_order_is_output_on_form
        html = as_p(mc_band_form()())
        @test mc_html_has(html, "albums-0-ORDER")
        @test !mc_html_has(html, "members-0-ORDER")
    end

    mc_block() do
        # test_sort_order_is_committed
        form = mc_band_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 0, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                   "albums-TOTAL_FORMS" => 2, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000,
                                   "albums-0-name" => "With The Beatles", "albums-0-id" => "", "albums-0-ORDER" => 2,
                                   "albums-0-songs-TOTAL_FORMS" => 0, "albums-0-songs-INITIAL_FORMS" => 0, "albums-0-songs-MAX_NUM_FORMS" => 1000,
                                   "albums-1-name" => "Please Please Me", "albums-1-id" => "", "albums-1-ORDER" => 1,
                                   "albums-1-songs-TOTAL_FORMS" => 0, "albums-1-songs-INITIAL_FORMS" => 0, "albums-1-songs-MAX_NUM_FORMS" => 1000))
        @test is_valid(form)
        beatles = save!(form)
        @test "Please Please Me" == get_queryset(beatles.albums)[1].name
        @test "With The Beatles" == get_queryset(beatles.albums)[2].name
    end

    mc_block() do
        # test_ignore_validation_on_deleted_items
        please_please_me = McAlbum(name = "Please Please Me", release_date = Date(1963, 3, 22))
        beatles = McBand(name = "The Beatles", albums = [please_please_me])
        save!(beatles)
        data = Dict{String,Any}("name" => "The Beatles", "members-TOTAL_FORMS" => 0, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                "albums-TOTAL_FORMS" => 1, "albums-INITIAL_FORMS" => 1, "albums-MAX_NUM_FORMS" => 1000,
                                "albums-0-name" => "With The Beatles", "albums-0-release_date" => "1963-02-31",      # invalid date
                                "albums-0-id" => please_please_me.id, "albums-0-ORDER" => 1,
                                "albums-0-songs-TOTAL_FORMS" => 0, "albums-0-songs-INITIAL_FORMS" => 0, "albums-0-songs-MAX_NUM_FORMS" => 1000)
        @test !is_valid(mc_band_form()(data; instance = beatles))
        data["albums-0-DELETE"] = "on"
        form = mc_band_form()(data; instance = beatles)
        @test is_valid(form)
        save!(form; commit = false)
        @test 0 == count(beatles.albums)
        @test 1 == count(get(objects(McBand); id = beatles.id).albums)
        save!(beatles)
        @test 0 == count(get(objects(McBand); id = beatles.id).albums)
    end

    mc_block() do
        # test_cluster_form_with_empty_formsets_list
        BandForm = clusterform_factory(McBand; formsets = Symbol[], fields = [:name])
        beatles = McBand(name = "The Beatles")
        save!(beatles)
        form = BandForm(Dict("name" => "The New Beatles"); instance = beatles)
        @test is_valid(form)
        save!(form; commit = false)
        @test 1 == count(filter(objects(McBand); name = "The Beatles"))
        save!(beatles)
        @test 0 == count(filter(objects(McBand); name = "The Beatles"))
    end

    mc_block() do
        # test_formsets_from_model_superclass_are_exposed (no tags field, no tagged_items formset: see the header)
        RestaurantForm = clusterform_factory(McRestaurant; fields = [:name, :serves_hot_dogs, :proprietor], formsets = [:menu_items, :reviews])
        @test "reviews" in first.(RestaurantForm.formsets)
        form = RestaurantForm(Dict("name" => "The Fat Duck", "menu_items-TOTAL_FORMS" => 0, "menu_items-INITIAL_FORMS" => 0, "menu_items-MAX_NUM_FORMS" => 1000,
                                   "reviews-TOTAL_FORMS" => 1, "reviews-INITIAL_FORMS" => 1, "reviews-MAX_NUM_FORMS" => 1000,
                                   "reviews-0-id" => "", "reviews-0-author" => "Michael Winner", "reviews-0-body" => "Rubbish."))
        @test is_valid(form)
        instance = save!(form; commit = false)
        @test count(instance.reviews) == 1
        @test first(instance.reviews).author == "Michael Winner"

        # test_formsets_from_model_superclass_with_explicit_formsets_def
        RestaurantForm = clusterform_factory(McRestaurant; formsets = (:menu_items, :reviews), fields = [:name, :serves_hot_dogs, :proprietor])
        @test "reviews" in first.(RestaurantForm.formsets)
        form = RestaurantForm(Dict("name" => "The Fat Duck", "menu_items-TOTAL_FORMS" => 0, "menu_items-INITIAL_FORMS" => 0, "menu_items-MAX_NUM_FORMS" => 1000,
                                   "reviews-TOTAL_FORMS" => 1, "reviews-INITIAL_FORMS" => 1, "reviews-MAX_NUM_FORMS" => 1000,
                                   "reviews-0-id" => "", "reviews-0-author" => "Michael Winner", "reviews-0-body" => "Rubbish."))
        @test is_valid(form)
        instance = save!(form; commit = false)
        @test count(instance.reviews) == 1
        @test first(instance.reviews).author == "Michael Winner"
    end

    mc_block() do
        # test_widgets_with_media
        WidgetWithMedia = Widget(:text; media = Media(js = ["test.js"], css = Dict("all" => ["test.css"])))
        form = clusterform_factory(McRestaurant; fields = [:name, :serves_hot_dogs, :proprietor], formsets = [:menu_items, :reviews],
                                   widgets = Dict(:name => WidgetWithMedia))()
        @test "test.js" in Juango.form_media(form).js
        @test ("all" => "test.css") in Juango.form_media(form).css

        # test_widgets_with_media_on_child_form: the media of the rows' widgets too
        FancyTextInput = Widget(:text; media = Media(js = ["fancy-text-input.js"]))
        FancyFileUploader = Widget(:file; media = Media(js = ["fancy-file-uploader.js"]))
        form = clusterform_factory(McGallery; fields = [:title], widgets = Dict(:title => FancyTextInput),
                                   formsets = Dict(:images => Dict(:fields => [:image], :widgets => Dict(:image => FancyFileUploader))))()
        @test "fancy-text-input.js" in Juango.form_media(form).js
        @test "fancy-file-uploader.js" in Juango.form_media(form).js

        # test_is_multipart_on_parent_form
        @test !is_multipart(clusterform_factory(McBand; formsets = [:members], fields = [:name])())
        @test is_multipart(clusterform_factory(McDocument; fields = [:title, :file])())

        # test_is_multipart_on_child_form
        @test is_multipart(clusterform_factory(McGallery; formsets = [:images], fields = [:title])())
    end

    mc_block() do
        # test_unique_together
        form = mc_band_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 2, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                   "members-0-name" => "John Lennon", "members-0-id" => "", "members-1-name" => "John Lennon", "members-1-id" => "",
                                   "albums-TOTAL_FORMS" => 0, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000))
        @test !is_valid(form)
        @test non_form_errors(form.formsets["members"]).messages == ["Please correct the duplicate data for band and name, which must be unique."]

        # test_unique_constraint
        form = clusterform_factory(McLog; fields = [:data], formsets = [:categories])(
            Dict("data" => "User signed in", "categories-TOTAL_FORMS" => 2, "categories-INITIAL_FORMS" => 0, "categories-MAX_NUM_FORMS" => 1000,
                 "categories-0-name" => "user", "categories-0-id" => "", "categories-1-name" => "user", "categories-1-id" => ""))
        @test !is_valid(form)
    end
end

@testset "modelcluster: FormWithM2MTest" begin
    function setup()
        james_joyce = create(McAuthor; name = "James Joyce")
        charles_dickens = create(McAuthor; name = "Charles Dickens")
        article = create(McArticle; title = "Test article", authors = [james_joyce])
        (; james_joyce, charles_dickens, article)
    end
    mc_block() do
        s = setup()
        # test_render_form_with_m2m
        ArticleForm = clusterform_factory(McArticle; fields = [:title, :authors])
        @test mc_html_has(as_p(ArticleForm(; instance = s.article)), "Test article")
        add!(s.article.authors, s.charles_dickens)
        html = as_p(ArticleForm(; instance = s.article))
        @test mc_html_has(html, "Test article")
        # (the authors in memory are the ones selected)
        @test count("selected", html.s) == 2
    end
    mc_block() do
        s = setup()
        # test_save_form_with_m2m
        ArticleForm = clusterform_factory(McArticle; fields = [:title, :authors], formsets = Symbol[])
        form = ArticleForm(Dict("title" => "Updated test article", "authors" => [string(s.charles_dickens.id)]); instance = s.article)
        @test is_valid(form)
        save!(form)
        # on both the in-memory instance and the database
        @test s.article.title == "Updated test article"
        @test collect(s.article.authors) == [s.charles_dickens]
        updated = get(objects(McArticle); pk = s.article.pk)
        @test updated.title == "Updated test article"
        @test collect(updated.authors) == [s.charles_dickens]
    end
    mc_block() do
        s = setup()
        # test_save_form_uncommitted_with_m2m
        ArticleForm = clusterform_factory(McArticle; fields = [:title, :authors], formsets = Symbol[])
        form = ArticleForm(Dict("title" => "Updated test article", "authors" => [string(s.charles_dickens.id)]); instance = s.article)
        @test is_valid(form)
        save!(form; commit = false)
        # the in-memory instance has title and authors updated,
        @test s.article.title == "Updated test article"
        @test collect(s.article.authors) == [s.charles_dickens]
        # the database record doesn't
        db_article = get(objects(McArticle); pk = s.article.pk)
        @test db_article.title == "Test article"
        @test collect(db_article.authors) == [s.james_joyce]
        # saving the object commits them
        save!(s.article)
        db_article = get(objects(McArticle); pk = s.article.pk)
        @test db_article.title == "Updated test article"
        @test collect(db_article.authors) == [s.charles_dickens]
    end
    mc_block() do
        s = setup()
        # test_create_form_with_standard_m2m
        ArticleForm = clusterform_factory(McArticle; fields = [:title, :authors, :comments], formsets = Symbol[])
        interesting_comment = create(McComment; content = "Interesting")
        form = ArticleForm(Dict("title" => "New article", "authors" => [string(s.james_joyce.id)], "comments" => [string(interesting_comment.id)]))
        @test is_valid(form)
        article = save!(form)
        @test article.pk !== nothing
        @test article.title == "New article"
        @test collect(article.authors) == [s.james_joyce]
        @test collect(article.comments) == [interesting_comment]
        db_article = get(objects(McArticle); pk = article.pk)
        @test collect(db_article.authors) == [s.james_joyce]
        @test collect(db_article.comments) == [interesting_comment]
    end
    mc_block() do
        s = setup()
        # test_defer_commit_with_standard_m2m
        ArticleForm = clusterform_factory(McArticle; fields = [:title, :authors, :comments], formsets = Symbol[])
        interesting_comment = create(McComment; content = "Interesting")
        form = ArticleForm(Dict("title" => "New article", "authors" => [string(s.james_joyce.id)], "comments" => [string(interesting_comment.id)]))
        @test is_valid(form)
        article = save!(form; commit = false)
        @test article.pk === nothing
        save!(article)
        @test article.pk !== nothing
        db_article = get(objects(McArticle); pk = article.pk)
        @test isempty(collect(db_article.comments))
        save_m2m!(form)
        db_article = get(objects(McArticle); pk = article.pk)
        @test collect(db_article.comments) == [interesting_comment]
    end
end

@testset "modelcluster: NestedClusterFormTest" begin
    nested_form() = clusterform_factory(McBand; fields = [:name], formsets = Dict(:members => [], :albums => Dict(:formsets => [:songs])))
    mc_block() do
        # test_no_nested_formsets_without_explicit_formset_definition
        BandForm = mc_band_form()
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", songs = [McSong(name = "I Saw Her Standing There"), McSong(name = "Misery")])])
        form = BandForm(; instance = beatles)
        @test 4 == length(form.formsets["albums"].forms)
        @test !haskey(form.formsets["albums"].forms[1].formsets, "songs")
        @test !mc_html_has(as_p(form), "songs")

        # test_nested_formsets
        BandForm = nested_form()
        @test !isempty(BandForm.formsets)
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", songs = [McSong(name = "I Saw Her Standing There"), McSong(name = "Misery")])])
        form = BandForm(; instance = beatles)
        @test 4 == length(form.formsets["albums"].forms)
        @test 5 == length(form.formsets["albums"].forms[1].formsets["songs"])
        @test mc_html_has(as_p(form), "songs")

        # test_empty_nested_formsets
        form = BandForm()
        @test 3 == length(form.formsets["albums"].forms)
        @test 3 == length(form.formsets["albums"].forms[1].formsets["songs"].forms)
    end

    mc_block() do
        # test_incoming_form_data
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", songs = [McSong(name = "I Saw Her Standing There")])])
        form = nested_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 0, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                  "albums-TOTAL_FORMS" => 1, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000,
                                  "albums-0-name" => "Please Please Me", "albums-0-id" => "", "albums-0-ORDER" => 1,
                                  "albums-0-songs-TOTAL_FORMS" => 2, "albums-0-songs-INITIAL_FORMS" => 1, "albums-0-songs-MAX_NUM_FORMS" => 1000,
                                  "albums-0-songs-0-name" => "I Saw Her Standing There", "albums-0-songs-0-DELETE" => "on", "albums-0-songs-0-id" => "",
                                  "albums-0-songs-1-name" => "Misery", "albums-0-songs-1-id" => ""); instance = beatles)
        @test is_valid(form)
        result = save!(form; commit = false)
        @test result === beatles
        @test 1 == count(beatles.albums)
        @test "Please Please Me" == first(beatles.albums).name
        @test 1 == count(get_queryset(first(beatles.albums).songs))
        @test "Misery" == first(first(beatles.albums).songs).name
        # not in the database yet
        @test !exists(filter(objects(McAlbum); name = "Please Please Me"))
        @test !exists(filter(objects(McSong); name = "Misery"))
        save!(beatles)
        @test exists(filter(objects(McBand); name = "The Beatles"))
        @test exists(filter(objects(McAlbum); name = "Please Please Me"))
        @test exists(filter(objects(McSong); name = "Misery"))
        @test !exists(filter(objects(McSong); name = "I Saw Her Standing There"))
    end

    mc_block() do
        # test_explicit_nested_formset_list
        form = clusterform_factory(McBand; formsets = Dict(:albums => Dict(:formsets => [:songs])), fields = [:name])()
        @test get(form.formsets, "albums", nothing) !== nothing
        @test get(form.formsets["albums"].forms[1].formsets, "songs", nothing) !== nothing
        @test mc_html_has(as_p(form), "albums")
        @test mc_html_has(as_p(form), "songs")

        # test_excluded_nested_formset_list
        form = clusterform_factory(McBand; formsets = Dict(:albums => Dict(:exclude_formsets => [:songs])), fields = [:name])()
        @test get(form.formsets, "albums", nothing) !== nothing
        @test mc_html_has(as_p(form), "albums")
        @test !mc_html_has(as_p(form), "songs")
    end

    nested_data(album, s1, s2) = Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 0, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                      "albums-TOTAL_FORMS" => 1, "albums-INITIAL_FORMS" => 1, "albums-MAX_NUM_FORMS" => 1000,
                                      "albums-0-name" => album.name, "albums-0-id" => album.id, "albums-0-ORDER" => 1,
                                      "albums-0-songs-TOTAL_FORMS" => 4, "albums-0-songs-INITIAL_FORMS" => 2, "albums-0-songs-MAX_NUM_FORMS" => 1000,
                                      "albums-0-songs-0-name" => s1.name, "albums-0-songs-0-DELETE" => "on", "albums-0-songs-0-id" => s1.id,
                                      "albums-0-songs-1-name" => s2.name, "albums-0-songs-1-id" => s2.id,
                                      "albums-0-songs-2-name" => "Anna", "albums-0-songs-2-id" => "",
                                      "albums-0-songs-3-name" => "", "albums-0-songs-3-id" => "")
    mc_block() do
        # test_saved_items
        first_song, second_song = McSong(name = "I Saw Her Standing There"), McSong(name = "Misery")
        album = McAlbum(name = "Please Please Me", songs = [first_song, second_song])
        beatles = McBand(name = "The Beatles", albums = [album])
        save!(beatles)
        @test album.id !== nothing && first_song.id !== nothing && second_song.id !== nothing
        form = nested_form()(nested_data(album, first_song, second_song); instance = beatles)
        @test is_valid(form)
        save!(form)
        @test exists(filter(objects(McSong); name = "Anna"))
        @test exists(filter(objects(McSong); name = "Misery"))
        @test !exists(filter(objects(McSong); name = "I Saw Her Standing There"))
    end

    mc_block() do
        # test_saved_items_with_non_db_relation
        first_song, second_song = McSong(name = "I Saw Her Standing There"), McSong(name = "Misery")
        album = McAlbum(name = "Please Please Me", songs = [first_song, second_song])
        beatles = McBand(name = "The Beatles", albums = [album])
        save!(beatles)
        # pack and unpack the record, so that the relation isn't backed by the database
        new_beatles = from_cluster_json(McBand, to_cluster_json(beatles))
        form = nested_form()(nested_data(album, first_song, second_song); instance = new_beatles)
        @test is_valid(form)
        save!(form)
        @test exists(filter(objects(McSong); name = "Anna"))
        @test !exists(filter(objects(McSong); name = "I Saw Her Standing There"))
    end

    mc_block() do
        # test_creation
        form = nested_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 0, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                  "albums-TOTAL_FORMS" => 1, "albums-INITIAL_FORMS" => 1, "albums-MAX_NUM_FORMS" => 1000,
                                  "albums-0-name" => "Please Please Me", "albums-0-id" => "", "albums-0-ORDER" => 1,
                                  "albums-0-songs-TOTAL_FORMS" => 4, "albums-0-songs-INITIAL_FORMS" => 2, "albums-0-songs-MAX_NUM_FORMS" => 1000,
                                  "albums-0-songs-0-name" => "I Saw Her Standing There", "albums-0-songs-0-id" => "",
                                  "albums-0-songs-1-name" => "Misery", "albums-0-songs-1-id" => "",
                                  "albums-0-songs-2-name" => "Anna", "albums-0-songs-2-DELETE" => "on", "albums-0-songs-2-id" => "",
                                  "albums-0-songs-3-name" => "", "albums-0-songs-3-id" => ""))
        @test is_valid(form)
        beatles = save!(form)
        @test beatles.id !== nothing
        @test "The Beatles" == beatles.name
        @test "The Beatles" == get(objects(McBand); id = beatles.id).name
        @test 1 == count(beatles.albums)
        @test 2 == count(first(beatles.albums).songs)
        @test exists(filter(objects(McSong); name = "I Saw Her Standing There"))
        @test !exists(filter(objects(McSong); name = "Anna"))

        # test_sort_order_is_output_on_form
        html = as_p(nested_form()())
        @test mc_html_has(html, "albums-0-ORDER")
        @test mc_html_has(html, "albums-0-songs-0-ORDER")
    end

    mc_block() do
        # test_sort_order_is_committed
        form = nested_form()(Dict("name" => "The Beatles", "members-TOTAL_FORMS" => 0, "members-INITIAL_FORMS" => 0, "members-MAX_NUM_FORMS" => 1000,
                                  "albums-TOTAL_FORMS" => 1, "albums-INITIAL_FORMS" => 0, "albums-MAX_NUM_FORMS" => 1000,
                                  "albums-0-name" => "Please Please Me", "albums-0-id" => "", "albums-0-ORDER" => 1,
                                  "albums-0-songs-TOTAL_FORMS" => 2, "albums-0-songs-INITIAL_FORMS" => 0, "albums-0-songs-MAX_NUM_FORMS" => 1000,
                                  "albums-0-songs-0-name" => "Misery", "albums-0-songs-0-id" => "", "albums-0-songs-0-ORDER" => 2,
                                  "albums-0-songs-1-name" => "I Saw Her Standing There", "albums-0-songs-1-id" => "", "albums-0-songs-1-ORDER" => 1))
        @test is_valid(form)
        beatles = save!(form)
        @test "I Saw Her Standing There" == get_queryset(first(beatles.albums).songs)[1].name
        @test "Misery" == get_queryset(first(beatles.albums).songs)[2].name
    end
end

# --- test_formset.py ----------------------------------------------------------------------------------------------

@testset "modelcluster: TransientFormsetTest" begin
    BandMembersFormset = transientmodelformset_factory(McBandMember; exclude = [:band], extra = 3, can_delete = true)
    mc_block() do
        # test_can_create_formset
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        fs = BandMembersFormset(; queryset = get_queryset(beatles.members))
        @test 5 == length(fs.forms)
        @test "John Lennon" == fs.forms[1].instance.name

        # test_incoming_formset_data
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "George Harrison")])
        fs = BandMembersFormset(Dict("form-TOTAL_FORMS" => 3, "form-INITIAL_FORMS" => 1, "form-MAX_NUM_FORMS" => 1000,
                                     "form-0-name" => "John Lennon", "form-0-id" => "", "form-1-name" => "Paul McCartney", "form-1-id" => "",
                                     "form-2-name" => "", "form-2-id" => ""); queryset = get_queryset(beatles.members))
        @test is_valid(fs)
        members = save!(fs; commit = false)
        @test 2 == length(members)
        @test "John Lennon" == members[1].name
        # not in the database yet
        @test !exists(filter(objects(McBandMember); name = "John Lennon"))
    end
    beatles_saved() = (john = McBandMember(name = "John Lennon"); paul = McBandMember(name = "Paul McCartney");
                       ringo = McBandMember(name = "Richard Starkey"); b = McBand(name = "The Beatles", members = [john, paul, ringo]);
                       save!(b); (b, john.id, paul.id, ringo.id))
    mc_block() do
        # test_save_commit_false
        beatles, john_id, paul_id, ringo_id = beatles_saved()
        @test john_id !== nothing && paul_id !== nothing
        fs = BandMembersFormset(Dict("form-TOTAL_FORMS" => 5, "form-INITIAL_FORMS" => 3, "form-MAX_NUM_FORMS" => 1000,
                                     "form-0-name" => "John Lennon", "form-0-DELETE" => "on", "form-0-id" => john_id,
                                     "form-1-name" => "Paul McCartney", "form-1-id" => paul_id,
                                     "form-2-name" => "Ringo Starr", "form-2-id" => ringo_id,           # changing an existing record
                                     "form-3-name" => "", "form-3-id" => "",
                                     "form-4-name" => "George Harrison", "form-4-id" => "");          # adding a record
                                queryset = get_queryset(beatles.members))
        @test is_valid(fs)
        updated = save!(fs; commit = false)
        @test 2 == length(updated)
        @test "Ringo Starr" == updated[1].name
        @test ringo_id == updated[1].id
        # not updated in the database yet
        @test "Richard Starkey" == get(objects(McBandMember); id = ringo_id).name
        @test "George Harrison" == updated[2].name
        @test updated[2].id === nothing
    end
    mc_block() do
        # test_save_commit_true
        beatles, john_id, paul_id, ringo_id = beatles_saved()
        fs = BandMembersFormset(Dict("form-TOTAL_FORMS" => 4, "form-INITIAL_FORMS" => 3, "form-MAX_NUM_FORMS" => 1000,
                                     "form-0-name" => "John Lennon", "form-0-DELETE" => "on", "form-0-id" => john_id,
                                     "form-1-name" => "Paul McCartney", "form-1-id" => paul_id,
                                     "form-2-name" => "Ringo Starr", "form-2-id" => ringo_id,
                                     "form-3-name" => "", "form-3-id" => ""); queryset = get_queryset(beatles.members))
        @test is_valid(fs)
        updated = save!(fs)
        @test 1 == length(updated)
        @test "Ringo Starr" == updated[1].name
        @test ringo_id == updated[1].id
        @test !exists(filter(objects(McBandMember); id = john_id))
        @test "Paul McCartney" == get(objects(McBandMember); id = paul_id).name
        @test beatles.id == get(objects(McBandMember); id = paul_id).band_id
        @test "Ringo Starr" == get(objects(McBandMember); id = ringo_id).name
        @test beatles.id == get(objects(McBandMember); id = ringo_id).band_id
    end
end

@testset "modelcluster: ChildFormsetTest" begin
    mc_block() do
        # test_can_create_formset
        beatles = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney")])
        BandMembersFormset = childformset_factory(McBand, McBandMember; extra = 3)
        fs = BandMembersFormset(; instance = beatles)
        @test 5 == length(fs.forms)
        @test "John Lennon" == fs.forms[1].instance.name

        # test_empty_formset
        @test 3 == length(BandMembersFormset().forms)
    end
    mc_block() do
        # test_save_commit_false
        john, paul, ringo = McBandMember(name = "John Lennon"), McBandMember(name = "Paul McCartney"), McBandMember(name = "Richard Starkey")
        beatles = McBand(name = "The Beatles", members = [john, paul, ringo])
        save!(beatles)
        john_id, paul_id, ringo_id = john.id, paul.id, ringo.id
        BandMembersFormset = childformset_factory(McBand, McBandMember; extra = 3)
        fs = BandMembersFormset(Dict("form-TOTAL_FORMS" => 5, "form-INITIAL_FORMS" => 3, "form-MAX_NUM_FORMS" => 1000,
                                     "form-0-name" => "John Lennon", "form-0-DELETE" => "on", "form-0-id" => john_id,
                                     "form-1-name" => "Paul McCartney", "form-1-id" => paul_id,
                                     "form-2-name" => "Ringo Starr", "form-2-id" => ringo_id,
                                     "form-3-name" => "", "form-3-id" => "",
                                     "form-4-name" => "George Harrison", "form-4-id" => ""); instance = beatles)
        @test is_valid(fs)
        updated = save!(fs; commit = false)
        # only the items that have been changed and not deleted
        @test 2 == length(updated)
        @test "Ringo Starr" == updated[1].name
        @test ringo_id == updated[1].id
        @test "George Harrison" == updated[2].name
        @test nothing === updated[2].id
        # not committed to the database yet
        @test exists(filter(objects(McBandMember); name = "John Lennon", id = john_id))
        @test "Richard Starkey" == get(objects(McBandMember); id = ringo_id).name
        @test !exists(filter(objects(McBandMember); name = "George Harrison"))
        commit!(beatles.members)
        # this creates, updates and deletes the rows
        @test "Ringo Starr" == get(objects(McBandMember); id = ringo_id).name
        @test exists(filter(objects(McBandMember); name = "George Harrison"))
        @test !exists(filter(objects(McBandMember); name = "John Lennon"))
    end
    mc_block() do
        # test_child_updates_without_ids
        john = McBandMember(name = "John Lennon")
        beatles = McBand(name = "The Beatles", members = [john])
        save!(beatles)
        john_id = john.id
        add!(beatles.members, McBandMember(name = "Paul McCartney"))
        BandMembersFormset = childformset_factory(McBand, McBandMember; extra = 3)
        fs = BandMembersFormset(Dict("form-TOTAL_FORMS" => 2, "form-INITIAL_FORMS" => 2, "form-MAX_NUM_FORMS" => 1000,
                                     "form-0-name" => "John Lennon", "form-0-id" => john_id,
                                     "form-1-name" => "Paul McCartney", "form-1-id" => ""); instance = beatles)   # (no way to tell this is 'paul')
        @test is_valid(fs)
        save!(fs; commit = false)
        @test 2 == count(beatles.members)
    end
    three(fs_class) = fs_class(Dict("form-TOTAL_FORMS" => 3, "form-INITIAL_FORMS" => 1, "form-MAX_NUM_FORMS" => 1000,
                                    "form-0-name" => "John Lennon", "form-0-id" => "", "form-1-name" => "Paul McCartney", "form-1-id" => "",
                                    "form-2-name" => "Ringo Starr", "form-2-id" => ""))
    two(fs_class) = fs_class(Dict("form-TOTAL_FORMS" => 2, "form-INITIAL_FORMS" => 1, "form-MAX_NUM_FORMS" => 1000,
                                  "form-0-name" => "John Lennon", "form-0-id" => "", "form-1-name" => "Paul McCartney", "form-1-id" => ""))
    one(fs_class) = fs_class(Dict("form-TOTAL_FORMS" => 1, "form-INITIAL_FORMS" => 1, "form-MAX_NUM_FORMS" => 1000,
                                  "form-0-name" => "John Lennon", "form-0-id" => ""))
    mc_block() do
        # test_max_num_ignored_in_validation_when_validate_max_false
        @test is_valid(three(childformset_factory(McBand, McBandMember; max_num = 2)))
        # test_max_num_fail_validation (Juango's formset errors have no codes: the too_many_forms message)
        fs = three(childformset_factory(McBand, McBandMember; max_num = 2, validate_max = true))
        @test !is_valid(fs)
        @test non_form_errors(fs).messages[1] == "Please submit at most 2 forms."
        # test_max_num_pass_validation
        @test is_valid(two(childformset_factory(McBand, McBandMember; max_num = 2, validate_max = true)))
        # test_min_num_ignored_in_validation_when_validate_max_false
        @test is_valid(one(childformset_factory(McBand, McBandMember; min_num = 2)))
        # test_min_num_fail_validation (too_few_forms)
        fs = one(childformset_factory(McBand, McBandMember; min_num = 2, validate_min = true))
        @test !is_valid(fs)
        @test non_form_errors(fs).messages[1] == "Please submit at least 2 forms."
        # test_min_num_pass_validation
        @test is_valid(two(childformset_factory(McBand, McBandMember; min_num = 2, validate_min = true)))
    end
end

@testset "modelcluster: ChildFormsetWithM2MTest" begin
    # (test_tags_save_with_commit_false and _true: not ported, see the header)
    function setup()
        james_joyce = create(McAuthor; name = "James Joyce")
        charles_dickens = create(McAuthor; name = "Charles Dickens")
        paper = create(McNewsPaper; title = "the daily record")
        article = create(McArticle; paper = paper, title = "Test article", authors = [james_joyce])
        ArticleFormset = childformset_factory(McNewsPaper, McArticle; exclude = [:categories, :tags], extra = 3)
        formset = ArticleFormset(Dict("form-TOTAL_FORMS" => 1, "form-INITIAL_FORMS" => 1, "form-MAX_NUM_FORMS" => 10,
                                      "form-0-id" => article.id, "form-0-title" => article.title,
                                      "form-0-authors" => [james_joyce.id, charles_dickens.id]); instance = paper)
        (; james_joyce, charles_dickens, article, formset)
    end
    mc_block() do
        s = setup()
        # test_save_with_commit_false
        @test is_valid(s.formset)
        updated_article = save!(s.formset; commit = false)[1]
        # in memory
        @test s.james_joyce in updated_article.authors
        @test s.charles_dickens in updated_article.authors
        # in the database
        db_article = get(objects(McArticle); id = s.article.id)
        @test s.james_joyce in db_article.authors
        @test !(s.charles_dickens in db_article.authors)
    end
    mc_block() do
        s = setup()
        # test_save_with_commit_true
        @test is_valid(s.formset)
        updated_article = save!(s.formset; commit = true)[1]
        db_article = get(objects(McArticle); id = s.article.id)
        @test s.james_joyce in db_article.authors
        @test s.charles_dickens in db_article.authors
        @test s.james_joyce in updated_article.authors
        @test s.charles_dickens in updated_article.authors
    end
end

@testset "modelcluster: OrderedFormsetTest" begin
    mc_block() do
        # test_saving_formset_preserves_order
        AlbumsFormset = childformset_factory(McBand, McAlbum; extra = 3, can_order = true)
        beatles = McBand(name = "The Beatles")
        fs = AlbumsFormset(Dict("form-TOTAL_FORMS" => 2, "form-INITIAL_FORMS" => 0, "form-MAX_NUM_FORMS" => 1000,
                                "form-0-name" => "With The Beatles", "form-0-id" => "", "form-0-ORDER" => "2",
                                "form-1-name" => "Please Please Me", "form-1-id" => "", "form-1-ORDER" => "1"); instance = beatles)
        @test is_valid(fs)
        save!(fs; commit = false)
        @test mc_names(beatles.albums) == ["Please Please Me", "With The Beatles"]
    end
end

@testset "modelcluster: NestedChildFormsetTest" begin
    AlbumsFormset = childformset_factory(McBand, McAlbum; formsets = [:songs], extra = 3)
    mc_block() do
        # test_can_create_formset
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", songs = [McSong(name = "I Saw Her Standing There"), McSong(name = "Misery")])])
        fs = AlbumsFormset(; instance = beatles)
        @test 4 == length(fs.forms)
        @test "Please Please Me" == fs.forms[1].instance.name
        @test 5 == length(fs.forms[1].formsets["songs"].forms)
        @test "I Saw Her Standing There" == fs.forms[1].formsets["songs"].forms[1].instance.name

        # test_empty_formset
        fs = AlbumsFormset()
        @test 3 == length(fs.forms)
        @test 3 == length(fs.forms[1].formsets["songs"].forms)
    end
    mc_block() do
        # test_save_commit_false
        first_song, second_song = McSong(name = "I Saw Her Standing There"), McSong(name = "Mystery")
        album = McAlbum(name = "Please Please Me", songs = [first_song, second_song])
        beatles = McBand(name = "The Beatles", albums = [album])
        save!(beatles)
        first_song_id, second_song_id = first_song.id, second_song.id
        fs = AlbumsFormset(Dict("form-TOTAL_FORMS" => 1, "form-INITIAL_FORMS" => 1, "form-MAX_NUM_FORMS" => 1000,
                                "form-0-name" => "Please Please Me", "form-0-id" => album.id,
                                "form-0-songs-TOTAL_FORMS" => 4, "form-0-songs-INITIAL_FORMS" => 2, "form-0-songs-MAX_NUM_FORMS" => 1000,
                                "form-0-songs-0-name" => "I Saw Her Standing There", "form-0-songs-0-DELETE" => "on", "form-0-songs-0-id" => first_song_id,
                                "form-0-songs-1-name" => "Misery", "form-0-songs-1-id" => second_song_id,      # changing an existing record
                                "form-0-songs-2-name" => "", "form-0-songs-2-id" => "",
                                "form-0-songs-3-name" => "Chains", "form-0-songs-3-id" => ""); instance = beatles)  # adding a record
        @test is_valid(fs)
        updated_albums = save!(fs; commit = false)
        # only the items that have been changed and not deleted
        @test 1 == length(updated_albums)
        @test "Please Please Me" == updated_albums[1].name
        @test 2 == count(updated_albums[1].songs)
        @test "Misery" == first(updated_albums[1].songs).name
        @test second_song_id == first(updated_albums[1].songs).id
        @test "Chains" == get_queryset(updated_albums[1].songs)[2].name
        @test nothing === get_queryset(updated_albums[1].songs)[2].id
        # not committed to the database yet
        @test exists(filter(objects(McSong); name = "I Saw Her Standing There", id = first_song_id))
        @test "Mystery" == get(objects(McSong); id = second_song_id).name
        @test !exists(filter(objects(McSong); name = "Chains"))
        commit!(first(beatles.albums).songs)
        # this creates, updates and deletes the rows
        @test "Misery" == get(objects(McSong); id = second_song_id).name
        @test exists(filter(objects(McSong); name = "Chains"))
        @test !exists(filter(objects(McSong); name = "I Saw Her Standing There"))
    end
    mc_block() do
        # test_child_updates_without_ids
        first_song = McSong(name = "I Saw Her Standing There")
        album = McAlbum(name = "Please Please Me", songs = [first_song])
        beatles = McBand(name = "The Beatles", albums = [album])
        save!(beatles)
        first_song_id = first_song.id
        add!(album.songs, McSong(name = "Misery"))
        fs = AlbumsFormset(Dict("form-TOTAL_FORMS" => 1, "form-INITIAL_FORMS" => 1, "form-MAX_NUM_FORMS" => 1000,
                                "form-0-name" => "Please Please Me", "form-0-id" => album.id,
                                "form-0-songs-TOTAL_FORMS" => 2, "form-0-songs-INITIAL_FORMS" => 2, "form-0-songs-MAX_NUM_FORMS" => 1000,
                                "form-0-songs-0-name" => "I Saw Her Standing There", "form-0-songs-0-id" => first_song_id,
                                "form-0-songs-1-name" => "Misery", "form-0-songs-1-id" => ""); instance = beatles)
        @test is_valid(fs)
        save!(fs; commit = false)
        @test 2 == count(first(beatles.albums).songs)
    end
end

@testset "modelcluster: ClusterForm and child formsets in templates" begin
    mc_block() do
        form = mc_band_form()(; instance = McBand(name = "The Beatles", members = [McBandMember(name = "John Lennon")]))
        out = tr("{% for f in form.formsets.members.forms %}[{{ f.instance.name }}]{% endfor %}|{{ form.formsets.members.management_form }}",
                 Dict("form" => form))
        @test first(out, 20) == "[John Lennon][][][]|"
        @test occursin("name=\"members-TOTAL_FORMS\"", out)
        @test occursin("name=\"members-__prefix__-name\"", Juango.as_p(Juango.empty_form(form.formsets["members"])).s)
    end
end

# --- beyond modelcluster's tests: what page revisions and copies need ------------------------------------------------

@testset "clusters: nested round trip and commit on save" begin
    mc_block() do
        author = create(McAuthor; name = "Author 1")
        beatles = McBand(name = "The Beatles", albums = [McAlbum(name = "Please Please Me", sort_order = 0,
                                                                 songs = [McSong(name = "Misery", sort_order = 0), McSong(name = "Anna", sort_order = 1)])])
        data = serializable_data(beatles)
        @test data["albums"][1]["songs"][2]["name"] == "Anna"
        restored = from_cluster_json(McBand, to_cluster_json(beatles))
        @test mc_names(first(restored.albums).songs) == ["Misery", "Anna"]
        save!(restored)
        @test mc_names(first(get(objects(McBand); pk = restored.pk).albums).songs) == ["Misery", "Anna"]
        # a revision of the saved band: children with their keys, read back and saved over the rows
        data = serializable_data(get(objects(McBand); pk = restored.pk))
        @test data["albums"][1]["pk"] !== nothing && data["albums"][1]["songs"][1]["pk"] !== nothing
        data["albums"][1]["songs"][1]["name"] = "Misery (remastered)"
        save!(from_serializable_data(McBand, data))
        @test count(objects(McSong)) == 2 && exists(filter(objects(McSong); name = "Misery (remastered)"))
        # a parental many-to-many field's keys
        article = McArticle(title = "Revised", authors = [author])
        art2 = from_serializable_data(McArticle, serializable_data(article))
        @test collect(art2.authors) == [author]
        # an object read from the database with nothing in memory: its save runs no query for its relations
        band = get(objects(McBand); pk = restored.pk)
        @test nq(() -> save!(band)) == 1
        # update_fields naming only fields: the relations in memory wait for a full save
        clear!(band.albums)
        save!(band; update_fields = [:name])
        @test count(get(objects(McBand); pk = band.pk).albums) == 1
        save!(band)
        @test count(get(objects(McBand); pk = band.pk).albums) == 0
    end
end
