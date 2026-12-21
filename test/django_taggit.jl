# Tags (django-taggit, #112): after taggit's tests (test_utils: parse_tags and edit_string_for_tags;
# tests.TaggableManagerTestCase: add, remove, set, clear, lookups, most_common, similar_objects, slugs,
# case insensitivity, deletion; TagFieldTests; the admin; remove_orphaned_tags).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct TgFood
    name = CharField(max_length = 50)
    tags = TaggableManager()
    Meta(table = "tg_food", app_label = "tg", ordering = ["id"])
end
Base.show(io::IO, f::TgFood) = print(io, f.name)
@model struct TgPet
    name = CharField(max_length = 50)
    tags = TaggableManager()
    Meta(table = "tg_pet", app_label = "tg", ordering = ["id"])
end
redirect_stdout(devnull) do
    ms = [TgFood, TgPet]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django-taggit: tags on any model (#112)" begin
    # test_utils.py: parse_tags
    @test parse_tags("one") == ["one"]
    @test parse_tags("one two") == ["one", "two"]
    @test parse_tags("one two three") == ["one", "three", "two"]
    @test parse_tags("one one two two") == ["one", "two"]
    @test parse_tags("one, two") == ["one", "two"]
    @test parse_tags("one two, three") == ["one two", "three"]
    @test parse_tags(",one two three") == ["one two three"]
    @test parse_tags("one, two, three, ") == ["one", "three", "two"]
    @test parse_tags("\"one\"") == ["one"]
    @test parse_tags("\"one two\"") == ["one two"]
    @test parse_tags("one \"two three\"") == ["one", "two three"]
    @test parse_tags("\"one two\" three, four") == ["four", "one two", "three"]
    @test parse_tags("\"one, two\" three") == ["one, two", "three"]
    @test parse_tags("one \"two") == ["one", "two"]                       # (a quote never closed)
    @test parse_tags("a-one, a-two and a-three") == ["a-one", "a-two and a-three"]
    @test parse_tags("") == String[] && parse_tags(nothing) == String[] && parse_tags(" , ,") == String[]
    # edit_string_for_tags
    @test edit_string_for_tags(["plain", "spaces here", "com,ma"]) == "\"com,ma\", \"spaces here\", plain"
    @test edit_string_for_tags(String[]) == ""
    override_settings(TAGGIT_TAGS_FROM_STRING = s -> split(s, "|"), TAGGIT_STRING_FROM_TAGS = ts -> join(ts, "|")) do
        @test parse_tags("a b|c") == ["a b", "c"] && edit_string_for_tags(["x", "y"]) == "x|y"
    end

    old = get(settings, :INSTALLED_APPS, nothing)
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.taggit"]))
    try
        migrate(verbose = false)
        @test isempty(Juango.makemigrations(app = "taggit", dry_run = true, verbose = false))     # (the migration matches the models)
        apple = create(TgFood; name = "apple")
        pear = create(TgFood; name = "pear")
        @test tag_names(apple) == String[]

        # add, remove, set, clear
        add_tags!(apple, "green")
        @test tag_names(apple) == ["green"]
        add_tags!(apple, "red", "green")                                    # (green is there already)
        @test tag_names(apple) == ["green", "red"] && count(objects(TaggitTag)) == 2
        add_tags!(pear, "green")
        @test count(objects(TaggitTag)) == 2 && count(objects(TaggitItem)) == 3
        remove_tags!(apple, "green")
        @test tag_names(apple) == ["red"] && tag_names(pear) == ["green"]
        @test exists(filter(TaggitTag; name = "green"))                    # (the tag stays)
        set_tags!(apple, ["green", "juicy"])
        @test tag_names(apple) == ["green", "juicy"]
        set_tags!(apple, "juicy, \"very sweet\"")
        @test tag_names(apple) == ["juicy", "very sweet"]
        set_tags!(apple, ["juicy"]; clear = true)
        @test tag_names(apple) == ["juicy"]
        clear_tags!(apple)
        @test tag_names(apple) == String[] && tag_names(pear) == ["green"]
        g = only(collect(filter(TaggitTag; name = "green")))
        add_tags!(apple, g, "red")                                          # (a tag object too)
        @test tag_names(apple) == ["green", "red"]
        @test [t.name for t in tags_for(apple)] == ["green", "red"]
        @test_throws ArgumentError add_tags!(TgFood(; name = "unsaved"), "x")
        @test_throws ArgumentError add_tags!(apple, "  ")

        # lookups through the relation, and the helpers
        @test [f.name for f in filter(TgFood; tags__tag__name = "green")] == ["apple", "pear"]
        @test [f.name for f in filter(TgFood; tags__tag__name = "red")] == ["apple"]
        @test [f.name for f in tagged_with(TgFood, "green", "red")] == ["apple"]
        @test [f.name for f in tagged_with(TgFood, "green", "red"; any = true)] == ["apple", "pear"]
        @test isempty(collect(tagged_with(TgFood, "blue")))
        @test [f.name for f in tagged_with(filter(TgFood; name = "pear"), "green")] == ["pear"]
        @test count(apple.tags) == 2                                        # (the items)
        @test Set(t.name for t in tags_for(TgFood)) == Set(["green", "red"])
        @test [t.name for t in tags_for(filter(TgFood; name = "pear"))] == ["green"]
        # the same tag on another model
        dog = create(TgPet; name = "dog")
        add_tags!(dog, "green", "furry")
        @test [f.name for f in tagged_with(TgFood, "furry")] == String[] && [p.name for p in tagged_with(TgPet, "green")] == ["dog"]
        @test Set(t.name for t in tags_for(TgFood)) == Set(["green", "red"])

        # most_common, similar_objects
        kiwi = create(TgFood; name = "kiwi")
        add_tags!(kiwi, "green", "red", "fuzzy")
        mc = most_common(TgFood)
        @test [(x.tag.name, x.num_times) for x in mc] == [("green", 3), ("red", 2), ("fuzzy", 1)]
        @test [x.tag.name for x in most_common(TgFood; min_count = 2)] == ["green", "red"]
        @test [(x.tag.name, x.num_times) for x in most_common(filter(TgFood; name__in = ["apple", "pear"]))] == [("green", 2), ("red", 1)]
        sim = similar_objects(apple)
        @test [(x.object.name, x.similar_tags) for x in sim] == [("kiwi", 2), ("pear", 1)]
        @test isempty(similar_objects(create(TgFood; name = "plain")))

        # slugs: unique, unicode kept (or not)
        t1 = Juango.get_tag("Hello World")
        @test t1.slug == "hello-world"
        t2 = Juango.get_tag("Hello-World")                                  # (another name, the same slug)
        @test t2.id != t1.id && t2.slug == "hello-world_1"
        @test Juango.get_tag("hello world!").slug == "hello-world_2"
        @test Juango.get_tag("café").slug == "café"
        override_settings(TAGGIT_STRIP_UNICODE_WHEN_SLUGIFYING = true) do
            @test Juango.get_tag("naïve").slug == "naive"
        end
        @test Juango.get_tag("!!!").slug == "tag"
        t3 = create(TaggitTag; name = "Saved Directly")                     # (pre_save fills a blank slug)
        @test t3.slug == "saved-directly"
        @test create(TaggitTag; name = "Own", slug = "mine").slug == "mine"
        # case-insensitive
        override_settings(TAGGIT_CASE_INSENSITIVE = true) do
            add_tags!(pear, "GREEN", "yellow")
            @test tag_names(pear) == ["green", "yellow"] && !any(t.name == "GREEN" for t in objects(TaggitTag))   # (in Julia: MySQL compares without case)
            remove_tags!(pear, "YELLOW")
            @test tag_names(pear) == ["green"]
            set_tags!(pear, ["Green", "ripe"])
            @test tag_names(pear) == ["green", "ripe"]
            @test [f.name for f in tagged_with(TgFood, "GREEN")] == ["apple", "pear", "kiwi"]
        end

        # deleting an object deletes its items, not the tags
        n = count(objects(TaggitItem))
        delete!(kiwi)
        @test count(objects(TaggitItem)) == n - 3 && exists(filter(TaggitTag; name = "fuzzy"))
        # and deleting a tag deletes its items
        delete!(only(collect(filter(TaggitTag; name = "red"))))
        @test tag_names(apple) == ["green"]
        io = IOBuffer(); call_command("remove_orphaned_tags"; stdout = io)
        @test occursin(r"Removed \d+ orphaned tags", String(take!(io))) && !exists(filter(TaggitTag; name = "fuzzy"))
        @test exists(filter(TaggitTag; name = "green"))

        # TagField
        F = Juango.Form(Pair{Symbol,Any}[:name => CharField(max_length = 50), :tags => TagField()]; data = Dict("name" => "fig", "tags" => "sweet, \"dried fruit\", sweet"))
        @test is_valid(F) && F.cleaned_data[:tags] == ["dried fruit", "sweet"]
        F2 = Juango.Form(Pair{Symbol,Any}[:tags => TagField()]; data = Dict("tags" => ""))
        @test !is_valid(F2) && haskey(F2.errors, :tags)                    # (required)
        F3 = Juango.Form(Pair{Symbol,Any}[:tags => TagField(blank = true)]; data = Dict("tags" => ""))
        @test is_valid(F3) && F3.cleaned_data[:tags] == String[]
        F4 = Juango.Form(Pair{Symbol,Any}[:tags => TagField()]; initial = Dict{Symbol,Any}(:tags => collect(tags_for(pear))))
        @test occursin("value=\"green, ripe\"", string(as_p(F4)))
        F5 = Juango.Form(Pair{Symbol,Any}[:tags => TagField()]; initial = Dict{Symbol,Any}(:tags => ["a b", "c"]))
        @test occursin("value=\"&quot;a b&quot;, c\"", string(as_p(F5)))
        fig = create(TgFood; name = "fig"); set_tags!(fig, F.cleaned_data[:tags])
        @test tag_names(fig) == ["dried fruit", "sweet"]

        # the admin
        @test Admin.is_registered(TaggitTag)
        @test string(only(collect(filter(TaggitTag; name = "green")))) == "green"
        @test Juango.modelmeta(TaggitTag).name == "Tag" && Juango.modelmeta(TaggitItem).name == "TaggedItem"

        # test_admin.py AdminTest.test_tag_merging (#573): "Merge selected tags", then the merge page (red and RED are
        # rouge and rojo here: MySQL's unique name compares without case)
        for M in (TaggitItem, TaggitTag, TgFood)
            delete!(objects(M))
        end
        m_apple = create(TgFood; name = "apple"); add_tags!(m_apple, "Red", "rouge")
        m_pear = create(TgFood; name = "pear"); add_tags!(m_pear, "rouge", "rojo")
        m_peach = create(TgFood; name = "peach"); add_tags!(m_peach, "rouge", "Yellow")
        su = create_superuser("tgadmin"; password = "secret")
        override_settings(ROOT_URLCONF = [path("admin/", Admin.urls())]) do
            c = Client(); force_login!(c, get(User; id = su.id))
            @test get(c, "/admin/taggit/taggittag/").status == 200
            pks = [get(TaggitTag; name = "rouge").pk, get(TaggitTag; name = "rojo").pk]
            r = post(c, "/admin/taggit/taggittag/", Dict("action" => "render_tag_form", "_selected_action" => string.(pks)))
            @test r.status == 302 && getheader(r, "Location") == reverse_url("admin:taggit_tag_merge_tags") == "/admin/taggit/taggittag/merge-tags/"
            @test c.session["selected_tag_ids"] == join(pks, ",")
            r = get(c, "/admin/taggit/taggittag/merge-tags/")
            @test r.status == 200 && occursin("New Tag Name", text(r)) && occursin("<b>rojo</b>", text(r))
            r = post(c, "/admin/taggit/taggittag/merge-tags/", Dict("new_tag_name" => "Red"))
            @test r.status == 302 && getheader(r, "Location") == "/admin/taggit/taggittag/"
            @test tag_names(m_apple) == ["Red"] && tag_names(m_pear) == ["Red"] && Set(tag_names(m_peach)) == Set(["Red", "Yellow"])
            @test !haskey(c.session, "selected_tag_ids")
            # (the merged tags are kept, unused: "Remove orphaned tags" removes them)
            @test exists(filter(TaggitTag; name = "rojo"))
            r = post(c, "/admin/taggit/taggittag/", Dict("action" => "remove_orphaned_tags_action",
                                                     "_selected_action" => string.(values_list(objects(TaggitTag), :pk; flat = true))))
            @test r.status == 302 && Set(values_list(objects(TaggitTag), :name; flat = true)) == Set(["Red", "Yellow"])
            # an invalid form shows the page again
            r = post(c, "/admin/taggit/taggittag/merge-tags/", Dict("new_tag_name" => ""))
            @test r.status == 200 && occursin("errorlist", text(r))
        end
        # merge_tags! on its own: into a new tag, or an existing one
        m_kiwi = create(TgFood; name = "kiwi"); add_tags!(m_kiwi, "green", "Yellow")
        merge_tags!([get(TaggitTag; name = "green")], "Lime")
        @test Set(tag_names(m_kiwi)) == Set(["Lime", "Yellow"]) && !exists(filter(TaggitTag; name = "green"))
        merge_tags!([get(TaggitTag; name = "Lime").pk], get(TaggitTag; name = "Yellow"))
        @test tag_names(m_kiwi) == ["Yellow"] && count(filter(TaggitItem; object_id = m_kiwi.id)) == 1

        # test_deduplicate_tags.py (#573)
        for M in (TaggitItem, TaggitTag, TgFood, TgPet)
            delete!(objects(M))
        end
        if !IS_MYSQL           # (MySQL's unique name compares without case: there are no such duplicates)
            d1 = create(TaggitTag; name = "Python"); d2 = create(TaggitTag; name = "python"); d3 = create(TaggitTag; name = "PYTHON")
            d_food = create(TgFood; name = "Apple"); d_pet = create(TgPet; name = "Fido")
            add_tags!(d_food, d1); add_tags!(d_pet, d2); add_tags!(d_pet, d3)
            # test_taggit_case_insensitive_not_enabled
            io = IOBuffer(); call_command("deduplicate_tags"; stdout = io)
            @test occursin("TAGGIT_CASE_INSENSITIVE is not enabled.", String(take!(io)))
            @test count(objects(TaggitTag)) == 3 && count(objects(TaggitItem)) == 3
            # test_deduplicate_tags
            override_settings(TAGGIT_CASE_INSENSITIVE = true) do
                io = IOBuffer(); call_command("deduplicate_tags"; stdout = io)
                @test occursin("Tag deduplication complete.", String(take!(io)))
            end
            @test count(objects(TaggitTag)) == 1 && count(objects(TaggitItem)) == 2
            @test exists(filter(TaggitTag; name__iexact = "python")) && only(collect(objects(TaggitTag))).name == "Python"
            @test count(filter(TaggitItem; tag__name__iexact = "python")) == 2
        end
    finally
        for M in (TaggitItem, TaggitTag, TgFood, TgPet)
            delete!(objects(M))
        end
        configure!(INSTALLED_APPS = old)
    end
end

# --- custom through and tag models (#458) -------------------------------------------------------------------------------
# taggit's tests/models.py: TaggedFood and TaggedPet (TaggedItemBase, a ForeignKey content_object), the tracked tag model
# (ItemBase with its own tag), a custom key (a ForeignKey to a CharField key; and a generic one with a text object id),
# the official tag (GenericTaggedItemBase with a tag model of its own), UUIDs (GenericUUIDTaggedItemBase), and two
# managers on one model. tests/tests.py's TaggableManagerTestCase runs on each (TaggableManagerDirectTestCase,
# ...DirectTrackedTestCase, ...DirectCustomPKTestCase, ...CustomPKTestCase, ...OfficialTestCase, ...UUIDTestCase), and
# TagModelTestCase's. Models are named Tgc, helpers tgc_.

@model struct TgcTaggedFood <: TaggedItemBase
    content_object = ForeignKey("TgcDirectFood"; on_delete = :CASCADE)
    Meta(table = "tgc_taggedfood", app_label = "tg", unique_together = [(:content_object, :tag)])
end
@model struct TgcTaggedPet <: TaggedItemBase
    content_object = ForeignKey("TgcDirectPet"; on_delete = :CASCADE)
    Meta(table = "tgc_taggedpet", app_label = "tg")
end
@model struct TgcDirectFood
    name = CharField(max_length = 50)
    tags = TaggableManager(through = "TgcTaggedFood")          # (by its name, as taggit's through = "TaggedFood")
    Meta(table = "tgc_directfood", app_label = "tg", ordering = ["id"])
end
@model struct TgcDirectPet
    name = CharField(max_length = 50)
    tags = TaggableManager(through = TgcTaggedPet)
    Meta(table = "tgc_directpet", app_label = "tg", ordering = ["id"])
end
@model struct TgcDirectHousePet <: TgcDirectPet
    trained = BooleanField(default = false)
    Meta(table = "tgc_directhousepet", app_label = "tg")
end

@model struct TgcTrackedTag <: TagBase
    created_by = CharField(max_length = 50)
    created_dt = DateTimeField(auto_now_add = true)
    description = TextField(blank = true, max_length = 255, null = true)
    Meta(table = "tgc_trackedtag", app_label = "tg")
end
@model struct TgcTaggedTrackedFood <: ItemBase
    content_object = ForeignKey("TgcDirectTrackedFood"; on_delete = :CASCADE)
    tag = ForeignKey(TgcTrackedTag; on_delete = :CASCADE, related_name = Symbol("%(class)s_items"))
    created_by = CharField(max_length = 50)
    created_dt = DateTimeField(auto_now_add = true)
    Meta(table = "tgc_taggedtrackedfood", app_label = "tg", unique_together = [(:content_object, :tag)])
end
@model struct TgcTaggedTrackedPet <: ItemBase
    content_object = ForeignKey("TgcDirectTrackedPet"; on_delete = :CASCADE)
    tag = ForeignKey(TgcTrackedTag; on_delete = :CASCADE, related_name = Symbol("%(class)s_items"))
    created_by = CharField(max_length = 50)
    created_dt = DateTimeField(auto_now_add = true)
    Meta(table = "tgc_taggedtrackedpet", app_label = "tg")
end
@model struct TgcDirectTrackedFood
    name = CharField(max_length = 50)
    tags = TaggableManager(through = TgcTaggedTrackedFood)
    Meta(table = "tgc_directtrackedfood", app_label = "tg", ordering = ["id"])
end
@model struct TgcDirectTrackedPet
    name = CharField(max_length = 50)
    tags = TaggableManager(through = TgcTaggedTrackedPet)
    Meta(table = "tgc_directtrackedpet", app_label = "tg", ordering = ["id"])
end
@model struct TgcDirectTrackedHousePet <: TgcDirectTrackedPet
    trained = BooleanField(default = false)
    Meta(table = "tgc_directtrackedhousepet", app_label = "tg")
end

@model struct TgcTaggedCustomPKFood <: TaggedItemBase
    content_object = ForeignKey("TgcDirectCustomPKFood"; on_delete = :CASCADE)
    Meta(table = "tgc_taggedcustompkfood", app_label = "tg", unique_together = [(:content_object, :tag)])
end
@model struct TgcTaggedCustomPKPet <: TaggedItemBase
    content_object = ForeignKey("TgcDirectCustomPKPet"; on_delete = :CASCADE)
    Meta(table = "tgc_taggedcustompkpet", app_label = "tg", unique_together = [(:content_object, :tag)])
end
@model struct TgcDirectCustomPKFood
    name = CharField(max_length = 50, primary_key = true)
    tags = TaggableManager(through = TgcTaggedCustomPKFood)
    Meta(table = "tgc_directcustompkfood", app_label = "tg", ordering = ["name"])
end
@model struct TgcDirectCustomPKPet
    name = CharField(max_length = 50, primary_key = true)
    tags = TaggableManager(through = TgcTaggedCustomPKPet)
    Meta(table = "tgc_directcustompkpet", app_label = "tg", ordering = ["name"])
end

"taggit's TaggedCustomPK (CommonGenericTaggedItemBase and TaggedItemBase): a text object id."
@model struct TgcTaggedCustomPK <: CommonGenericTaggedItemBase
    tag = ForeignKey(TaggitTag; on_delete = :CASCADE, related_name = :tgc_custompk_items)
    object_id = CharField(max_length = 50, verbose_name = "Object id", db_index = true)
    Meta(table = "tgc_taggedcustompk", app_label = "tg", unique_together = [(:object_id, :tag)])
end
@model struct TgcCustomPKFood
    name = CharField(max_length = 50, primary_key = true)
    tags = TaggableManager(through = TgcTaggedCustomPK)
    Meta(table = "tgc_custompkfood", app_label = "tg", ordering = ["name"])
end
@model struct TgcCustomPKPet
    name = CharField(max_length = 50, primary_key = true)
    tags = TaggableManager(through = TgcTaggedCustomPK)
    Meta(table = "tgc_custompkpet", app_label = "tg", ordering = ["name"])
end

@model struct TgcOfficialTag <: TagBase
    official = BooleanField(default = false)
    Meta(table = "tgc_officialtag", app_label = "tg")
end
@model struct TgcOfficialThroughModel <: GenericTaggedItemBase
    tag = ForeignKey(TgcOfficialTag; related_name = :tagged_items, on_delete = :CASCADE)
    extra_field = CharField(max_length = 10)
    Meta(table = "tgc_officialthroughmodel", app_label = "tg", unique_together = [(:content_type, :object_id, :tag)])
end
@model struct TgcOfficialFood
    name = CharField(max_length = 50)
    tags = TaggableManager(through = TgcOfficialThroughModel, related_query_name = :officialfood)
    Meta(table = "tgc_officialfood", app_label = "tg", ordering = ["id"])
end
@model struct TgcOfficialPet
    name = CharField(max_length = 50)
    tags = TaggableManager(through = TgcOfficialThroughModel, related_query_name = :officialpet)
    Meta(table = "tgc_officialpet", app_label = "tg", ordering = ["id"])
end
@model struct TgcOfficialHousePet <: TgcOfficialPet
    trained = BooleanField(default = false)
    Meta(table = "tgc_officialhousepet", app_label = "tg")
end

@model struct TgcUUIDTag <: TagBase
    id = UUIDField(primary_key = true, default = Juango.uuid4, editable = false)
    Meta(table = "tgc_uuidtag", app_label = "tg")
end
@model struct TgcUUIDTaggedItem <: GenericUUIDTaggedItemBase
    tag = ForeignKey(TgcUUIDTag; related_name = Symbol("%(app_label)s_%(class)s_items"), on_delete = :CASCADE)
    Meta(table = "tgc_uuidtaggeditem", app_label = "tg")
end
@model struct TgcUUIDFood
    id = UUIDField(primary_key = true, default = Juango.uuid4, editable = false)
    name = CharField(max_length = 50)
    tags = TaggableManager(through = "TgcUUIDTaggedItem", related_query_name = :uuidfood)
    created_at = DateTimeField(auto_now_add = true)
    Meta(table = "tgc_uuidfood", app_label = "tg", ordering = ["created_at"])
end
@model struct TgcUUIDPet
    id = UUIDField(primary_key = true, default = Juango.uuid4, editable = false)
    name = CharField(max_length = 50)
    tags = TaggableManager(through = "TgcUUIDTaggedItem", related_query_name = :uuidpet)
    created_at = DateTimeField(auto_now_add = true)
    Meta(table = "tgc_uuidpet", app_label = "tg", ordering = ["created_at"])
end

# (two TaggableManagers with through models of their own; and with generic ones)
@model struct TgcThrough1 <: TaggedItemBase
    content_object = ForeignKey("TgcMultipleTags"; on_delete = :CASCADE)
    Meta(table = "tgc_through1", app_label = "tg")
end
@model struct TgcThrough2 <: TaggedItemBase
    content_object = ForeignKey("TgcMultipleTags"; on_delete = :CASCADE)
    Meta(table = "tgc_through2", app_label = "tg")
end
@model struct TgcMultipleTags
    tags1 = TaggableManager(through = TgcThrough1)
    tags2 = TaggableManager(through = TgcThrough2)
    Meta(table = "tgc_multipletags", app_label = "tg")
end
@model struct TgcThroughGFK <: GenericTaggedItemBase
    tag = ForeignKey(TaggitTag; related_name = :tgc_gfk_items, on_delete = :CASCADE)
    Meta(table = "tgc_throughgfk", app_label = "tg")
end
@model struct TgcMultipleTagsGFK
    tags1 = TaggableManager()
    tags2 = TaggableManager(through = TgcThroughGFK)
    Meta(table = "tgc_multipletagsgfk", app_label = "tg")
end
for T in (TgcDirectFood, TgcDirectPet, TgcDirectTrackedFood, TgcDirectTrackedPet, TgcDirectCustomPKFood, TgcDirectCustomPKPet,
          TgcCustomPKFood, TgcCustomPKPet, TgcOfficialFood, TgcOfficialPet, TgcUUIDFood, TgcUUIDPet)
    @eval Base.show(io::IO, f::$T) = print(io, f.name)
end

const TGC_MODELS = Any[TgcDirectFood, TgcDirectPet, TgcDirectHousePet, TgcTaggedFood, TgcTaggedPet,
                       TgcTrackedTag, TgcDirectTrackedFood, TgcDirectTrackedPet, TgcDirectTrackedHousePet, TgcTaggedTrackedFood, TgcTaggedTrackedPet,
                       TgcDirectCustomPKFood, TgcDirectCustomPKPet, TgcTaggedCustomPKFood, TgcTaggedCustomPKPet,
                       TgcCustomPKFood, TgcCustomPKPet, TgcTaggedCustomPK,
                       TgcOfficialTag, TgcOfficialFood, TgcOfficialPet, TgcOfficialHousePet, TgcOfficialThroughModel,
                       TgcUUIDTag, TgcUUIDFood, TgcUUIDPet, TgcUUIDTaggedItem,
                       TgcMultipleTags, TgcThrough1, TgcThrough2, TgcMultipleTagsGFK, TgcThroughGFK]
redirect_stdout(devnull) do
    Juango.sync_models!(TGC_MODELS); append!(PORT_MODELS, TGC_MODELS)
end

"A configuration of taggit's TaggableManagerTestCase: its models, and what its keys allow."
tgc_case(name, food, pet, housepet, item, tag; natural = false, uuid = false, unique = true, traverse = nothing) =
    (; name, food, pet, housepet, item, tag, natural, uuid, unique, traverse)
const TGC_CASES = [
    tgc_case("Direct", TgcDirectFood, TgcDirectPet, TgcDirectHousePet, TgcTaggedFood, TaggitTag; traverse = "tg_tgctaggedpet_items__content_object__name"),
    tgc_case("DirectTracked", TgcDirectTrackedFood, TgcDirectTrackedPet, TgcDirectTrackedHousePet, TgcTaggedTrackedFood, TgcTrackedTag;
             traverse = "tgctaggedtrackedpet_items__content_object__name"),
    tgc_case("DirectCustomPK", TgcDirectCustomPKFood, TgcDirectCustomPKPet, nothing, TgcTaggedCustomPKFood, TaggitTag; natural = true,
             traverse = "tg_tgctaggedcustompkpet_items__content_object__name"),
    tgc_case("CustomPK", TgcCustomPKFood, TgcCustomPKPet, nothing, TgcTaggedCustomPK, TaggitTag; natural = true),
    tgc_case("Official", TgcOfficialFood, TgcOfficialPet, TgcOfficialHousePet, TgcOfficialThroughModel, TgcOfficialTag;
             traverse = "tagged_items__officialpet__name"),
    tgc_case("UUID", TgcUUIDFood, TgcUUIDPet, nothing, TgcUUIDTaggedItem, TgcUUIDTag; uuid = true, unique = false,
             traverse = "tg_tgcuuidtaggeditem_items__uuidpet__name"),
]
tgc_names(qs) = sort!([string(x.name) for x in qs])
"How many queries `f()` runs."
tgc_nq(f) = Juango.count_queries(f)[2]
"Make a food or pet of a case (a natural key: its name is its key)."
tgc_make(T, name; kw...) = create(T; name = name, kw...)
"Empty the tables of the custom through models' tests."
tgc_clear!() = foreach(M -> delete!(objects(M)), reverse(vcat(TGC_MODELS, Any[TaggitItem, TaggitTag])))

@testset "django-taggit: custom through and tag models (#458)" begin
    old = get(settings, :INSTALLED_APPS, nothing)
    configure!(INSTALLED_APPS = vcat(Juango.default_installed_apps(), ["juango.taggit"]))
    try
        migrate(verbose = false)
        # test_field_api (the field's model and its tag model)
        for c in TGC_CASES
            g = Juango.taggit_manager(c.food)
            @test g.name === :tags && Juango.taggit_tag_model(g) === c.tag && Juango.taggit_through(g) === c.item
            @test Juango.taggit_tag_model(c.food) === c.tag
        end
        @test Juango.grel_is_direct(Juango.taggit_manager(TgcDirectFood)) && !Juango.grel_is_direct(Juango.taggit_manager(TgcOfficialFood))
        for c in TGC_CASES
            @testset "TaggableManager$(c.name)TestCase" begin
                tgc_clear!()
                # test_add_tag
                apple = tgc_make(c.food, "apple")
                @test tag_names(apple) == String[] && isempty(collect(tags_for(c.food)))
                add_tags!(apple, "green")
                @test tag_names(apple) == ["green"] && tgc_names(tags_for(c.food)) == ["green"]
                pear = tgc_make(c.food, "pear")
                add_tags!(pear, "green")
                @test tag_names(pear) == ["green"] && tgc_names(tags_for(c.food)) == ["green"]
                add_tags!(apple, "red")
                @test tag_names(apple) == ["green", "red"] && tgc_names(tags_for(c.food)) == ["green", "red"]
                @test [x.tag.name for x in most_common(c.food)] == ["green", "red"]
                @test [x.tag.name for x in most_common(c.food; min_count = 2)] == ["green"]
                remove_tags!(apple, "green")
                @test tag_names(apple) == ["red"] && tgc_names(tags_for(c.food)) == ["green", "red"]
                tag = create(c.tag; name = "delicious")
                @test tag.slug == "delicious"                               # (a tag model of its own gets a slug too)
                add_tags!(apple, tag)
                @test tag_names(apple) == ["delicious", "red"]
                @test all(t -> t isa c.tag, tags_for(apple))
                delete!(apple)
                @test tgc_names(tags_for(c.food)) == ["green"]
                # test_require_pk (a CharField or UUID key is never empty: taggit can't tell, nor can Juango)
                (c.natural || c.uuid) || @test_throws ArgumentError add_tags!(c.food(; name = "unsaved"), "x")
                # test_delete_obj
                tgc_clear!()
                apple = tgc_make(c.food, "apple"); add_tags!(apple, "red")
                @test tag_names(apple) == ["red"]
                strawberry = tgc_make(c.food, "strawberry"); add_tags!(strawberry, "red")
                delete!(apple)
                @test tag_names(strawberry) == ["red"]
                # test_delete_bulk (a pet with the food's key keeps its tags)
                tgc_clear!()
                apple = tgc_make(c.food, "apple")
                kitty = c.natural ? tgc_make(c.pet, "apple") : c.uuid ? tgc_make(c.pet, "kitty"; id = apple.pk) : tgc_make(c.pet, "kitty"; id = apple.pk)
                add_tags!(apple, "red", "delicious", "fruit")
                add_tags!(kitty, "feline")
                delete!(objects(c.food))
                @test tag_names(kitty) == ["feline"]
                # test_lookup_by_tag
                tgc_clear!()
                apple = tgc_make(c.food, "apple"); add_tags!(apple, "red", "green")
                pear = tgc_make(c.food, "pear"); add_tags!(pear, "green")
                @test tgc_names(filter(c.food; tags__tag__name__in = ["red"])) == ["apple"]
                @test tgc_names(distinct(filter(c.food; tags__tag__name__in = ["green"]))) == ["apple", "pear"]
                kitty = tgc_make(c.pet, "kitty"); add_tags!(kitty, "fuzzy", "red")
                dog = tgc_make(c.pet, "dog"); add_tags!(dog, "woof", "red")
                @test tgc_names(distinct(filter(c.food; tags__tag__name__in = ["red"]))) == ["apple"]
                woof = get(objects(c.tag); name = "woof")
                @test tgc_names(filter(c.pet; tags__tag__in = [woof])) == ["dog"]
                if c.housepet !== nothing
                    cat = create(c.housepet; name = "cat", trained = true)
                    add_tags!(cat, "fuzzy")
                    @test tag_names(cat) == ["fuzzy"]
                    @test tgc_names(filter(c.pet; tags__tag__name__in = ["fuzzy"])) == ["cat", "kitty"]
                end
                # test_exclude
                guava = tgc_make(c.food, "guava")
                add_tags!(pear, "delicious")
                @test tgc_names(exclude(c.food; tags__tag__name__in = ["red"])) == ["guava", "pear"]
                # test_similarity_by_tag
                tgc_clear!()
                apple = tgc_make(c.food, "apple"); add_tags!(apple, "green", "juicy", "small", "sour")
                pear = tgc_make(c.food, "pear"); add_tags!(pear, "green", "juicy", "small", "sweet")
                watermelon = tgc_make(c.food, "watermelon"); add_tags!(watermelon, "green", "juicy", "large", "sweet")
                sim = similar_objects(apple)
                @test [x.object.name for x in sim] == ["pear", "watermelon"] && [x.similar_tags for x in sim] == [3, 2]
                # test_tag_reuse
                tgc_clear!()
                apple = tgc_make(c.food, "apple"); add_tags!(apple, "juicy", "juicy")
                @test tag_names(apple) == ["juicy"]
                # test_taggeditem_str
                @test string(first(objects(c.item))) == "apple tagged with juicy"
                # test_query_traverse (a tag's items' objects)
                if c.traverse !== nothing
                    spot = tgc_make(c.pet, "Spot"); spike = tgc_make(c.pet, "Spike")
                    add_tags!(spot, "scary"); add_tags!(spike, "fluffy")
                    @test tgc_names(filter(objects(c.tag); Dict(Symbol(c.traverse) => "Spot")...)) == ["scary"]
                end
                # test_names_method, test_slugs_method
                tgc_clear!()
                apple = tgc_make(c.food, "apple"); add_tags!(apple, "green"); add_tags!(apple, "red")
                @test tag_names(apple) == ["green", "red"]
                add_tags!(apple, "green and juicy")
                @test sort(tag_slugs(apple)) == ["green", "green-and-juicy", "red"]
                # test_prefetch_related (and with a shared tag): the items with their tags in one query
                tgc_clear!()
                apple = tgc_make(c.food, "apple"); add_tags!(apple, "1", "2")
                orange = tgc_make(c.food, "orange"); add_tags!(orange, "2", "4")
                foods = nothing
                @test tgc_nq(() -> (foods = collect(prefetch_related(objects(c.food), :tags)))) == 2
                got = nothing
                @test tgc_nq(() -> (got = Dict(string(f.name) => Set(string(i.tag.name) for i in f.tags) for f in foods))) == 0
                @test got == Dict("apple" => Set(["1", "2"]), "orange" => Set(["2", "4"]))
                @test tgc_nq(() -> [tag_names(f) for f in foods]) == 0
                # test_with_case_insensitive_option (and with creation, new and old)
                tgc_clear!()
                override_settings(TAGGIT_CASE_INSENSITIVE = true) do
                    spain = create(c.tag; name = "Spain", slug = "spain")
                    orange = tgc_make(c.food, "orange"); add_tags!(orange, "spain")
                    @test [t.pk for t in tags_for(orange)] == [spain.pk]
                    orange2 = tgc_make(c.food, "orange2"); add_tags!(orange2, "valencia", "Valencia")
                    @test length(tag_names(orange2)) == 1
                    add_tags!(orange2, "VALENCIA", "Seville")
                    @test tag_names(orange2) == ["Seville", "valencia"]
                end
                # test_tag_uniqueness
                if c.unique
                    tgc_clear!()
                    apple = tgc_make(c.food, "apple")
                    tag = create(c.tag; name = "juice", slug = "juicy")
                    create(c.item; tag = tag, content_object = apple)
                    @test_throws Juango.IntegrityError atomic(() -> create(c.item; tag = tag, content_object = apple))
                end
                # set_tags! and clear_tags! (taggit's set and clear)
                tgc_clear!()
                apple = tgc_make(c.food, "apple"); set_tags!(apple, ["a", "b"])
                @test tag_names(apple) == ["a", "b"]
                set_tags!(apple, "b, c")
                @test tag_names(apple) == ["b", "c"]
                @test [f.name for f in tagged_with(c.food, "b", "c")] == ["apple"] && isempty(collect(tagged_with(c.food, "a")))
                clear_tags!(apple)
                @test tag_names(apple) == String[] && exists(filter(objects(c.tag); name = "c"))
                # TagModelTestCase: test_unique_slug, test_update, test_add, test_integers, test_gt, test_lt
                tgc_clear!()
                apple = tgc_make(c.food, "apple")
                add_tags!(apple, "Red", "red")                              # (one tag on MySQL, which compares names without case)
                @test sort(tag_slugs(apple)) == (IS_MYSQL ? ["red"] : ["red", "red_1"])
                special = create(c.tag; name = "special"); save!(special)
                @test get(objects(c.tag); name = "special").slug == "special"
                yummy = create(c.tag; name = "yummy"); add_tags!(apple, yummy)
                @test "yummy" in tag_names(apple)
                @test (try add_tags!(apple, 1); "" catch e; e.msg end) == "Cannot add 1 (Int64). Expected $(nameof(c.tag)) or a string."
                high = create(c.tag; name = "high"); low = create(c.tag; name = "Low")
                @test low > high && !(high > low) && high < low && !(low < high)
            end
        end

        @testset "TaggableManagerOfficialTestCase: the official tag's fields" begin
            tgc_clear!()
            # test_extra_fields (a lookup through to the tag model's own fields)
            create(TgcOfficialTag; name = "red")
            create(TgcOfficialTag; name = "delicious", official = true)
            apple = create(TgcOfficialFood; name = "apple"); add_tags!(apple, "delicious", "red")
            pear = create(TgcOfficialFood; name = "Pear"); add_tags!(pear, "delicious")
            @test get(objects(TgcOfficialFood); tags__tag__official = false).pk == apple.pk
            # test_get_tags_with_count
            tgc_clear!()
            apple = create(TgcOfficialFood; name = "apple"); add_tags!(apple, "red", "green", "delicious")
            pear = create(TgcOfficialFood; name = "pear"); add_tags!(pear, "green", "delicious")
            info = collect(annotate(filter(TgcOfficialTag; tagged_items__officialfood__id__in = [apple.id, pear.id], name = "green"),
                                    n = Count("tagged_items")))
            @test only(info).n == 2
            # test_taggeditem_through_defaults
            tgc_clear!()
            kiwi = create(TgcOfficialFood; name = "kiwi")
            add_tags!(kiwi, "juicy"; through_defaults = Dict(:extra_field => "green"))
            @test string(first(objects(TgcOfficialThroughModel))) == "kiwi tagged with juicy"
            @test first(objects(TgcOfficialThroughModel)).extra_field == "green"
            # CustomTagCreationTestCase.test_model_manager_add (tag_kwargs)
            tgc_clear!()
            apple = create(TgcOfficialFood; name = "apple")
            add_tags!(apple, "foo", "bar"; tag_kwargs = Dict(:official => true))
            add_tags!(apple, "baz", "wow"; tag_kwargs = Dict(:official => false))
            @test count(tags_for(apple)) == 4
            @test count(filter(tags_for(apple); official = true)) == 2 && count(filter(tags_for(apple); official = false)) == 2
            # (deleting a tag of its own deletes its items)
            delete!(get(objects(TgcOfficialTag); name = "foo"))
            @test tag_names(apple) == ["bar", "baz", "wow"]
        end

        @testset "two TaggableManagers on a model (taggit's MultipleTags and MultipleTagsGFK)" begin
            tgc_clear!()
            for M in (TgcMultipleTags, TgcMultipleTagsGFK)
                m = create(M)
                add_tags!(m, "one"; manager = :tags1)
                add_tags!(m, "two", "three"; manager = :tags2)
                @test tag_names(m; manager = :tags1) == ["one"] && tag_names(m; manager = :tags2) == ["three", "two"]
                @test tag_names(m) == ["one"]                               # (the first manager)
                @test [x.pk for x in filter(M; tags1__tag__name = "one")] == [m.pk] && isempty(collect(filter(M; tags1__tag__name = "two")))
                @test [x.pk for x in filter(M; tags2__tag__name = "two")] == [m.pk]
                ms = collect(prefetch_related(objects(M), :tags1, :tags2))
                @test tgc_nq(() -> (tag_names(ms[1]; manager = :tags1), tag_names(ms[1]; manager = :tags2))) == 0
                remove_tags!(m, "two"; manager = :tags2)
                @test tag_names(m; manager = :tags2) == ["three"] && tag_names(m; manager = :tags1) == ["one"]
                @test_throws ArgumentError tag_names(m; manager = :nosuch)
                delete!(m)
            end
            @test count(objects(TgcThrough1)) == 0 && count(objects(TgcThroughGFK)) == 0
        end

        @testset "a TagField of a tag model of its own" begin
            tgc_clear!()
            apple = create(TgcOfficialFood; name = "apple"); add_tags!(apple, "two words", "plain")
            F = Juango.Form(Pair{Symbol,Any}[:tags => TagField()]; initial = Dict{Symbol,Any}(:tags => collect(tags_for(apple))))
            @test occursin("value=\"&quot;two words&quot;, plain\"", string(as_p(F)))
        end
    finally
        tgc_clear!()
        configure!(INSTALLED_APPS = old)
    end
end
