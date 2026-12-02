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
    finally
        for M in (TaggitItem, TaggitTag, TgFood, TgPet)
            delete!(objects(M))
        end
        configure!(INSTALLED_APPS = old)
    end
end
