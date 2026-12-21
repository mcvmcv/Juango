# Django's fixtures_regress tests, ported (#227): loaddata's errors and warnings, forward references, and
# serializers.sort_dependencies.
# julia --project=test test/django_fixtures_regress.jl   (see setup.jl)
#
# The fixtures (test/fixtures_regress) are Django's (BSD licence), copied with their model labels pointing at these
# models (fixtures_regress.animal is fixtures_regress.dfranimal). A manager's get_by_natural_key is Juango's
# `get_by_natural_key(::Type{T}, key...)`. Not translated: dumpdata's verbosity and output tests,
# test_unimportable_serializer (SERIALIZATION_MODULES), test_pg_sequence_resetting_checks, and
# NaturalKeyFixtureOnOtherDatabaseTests' "other" database (its fixture loads into the default one here).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DfrAnimal
    name = CharField(max_length = 150)
    latin_name = CharField(max_length = 150)
    count = IntegerField()
    weight = FloatField()
    Meta(table = "dfr_animal", app_label = "fixtures_regress")
end
@model struct DfrAbsolute
    name = CharField(max_length = 40)
    Meta(table = "dfr_absolute", app_label = "fixtures_regress")
end
@model struct DfrStore
    name = CharField(max_length = 255, unique = true)
    main = ForeignKey(:self; on_delete = :SET_NULL, null = true)
    Meta(table = "dfr_store", app_label = "fixtures_regress", ordering = [:name])
end
@model struct DfrPerson
    name = CharField(max_length = 255, unique = true)
    Meta(table = "dfr_person", app_label = "fixtures_regress", ordering = [:name])
end
@model struct DfrBook
    name = CharField(max_length = 255)
    author = ForeignKey(DfrPerson; on_delete = :CASCADE)
    stores = ManyToManyField(DfrStore)
    Meta(table = "dfr_book", app_label = "fixtures_regress", ordering = [:name])
end
@model struct DfrM2MToSelf
    parent = ManyToManyField(:self; blank = true)
    Meta(table = "dfr_m2mtoself", app_label = "fixtures_regress")
end
for (i, dep) in ((1, 2), (2, 1), (3, 3), (4, 5), (5, 6), (6, 4))
    T = Symbol(:DfrCircle, i)
    @eval @model struct $T
        name = CharField(max_length = 255, unique = true)
        Meta(table = $("dfr_circle$i"), app_label = "fixtures_regress")
    end
    @eval Juango.natural_key(o::$T) = (o.name,)
    @eval Juango.natural_key_dependencies(::Type{$T}) = [$("fixtures_regress.dfrcircle$dep")]
end
@model struct DfrExternalDependency
    name = CharField(max_length = 255, unique = true)
    Meta(table = "dfr_externaldependency", app_label = "fixtures_regress")
end
Juango.natural_key(o::DfrStore) = (o.name,)
Juango.get_by_natural_key(::Type{DfrStore}, k) = get(DfrStore; name = k)
Juango.natural_key(o::DfrPerson) = (o.name,)
Juango.get_by_natural_key(::Type{DfrPerson}, k) = get(DfrPerson; name = k)
Juango.natural_key_dependencies(::Type{DfrPerson}) = ["fixtures_regress.dfrstore"]
Juango.natural_key(o::DfrExternalDependency) = (o.name,)
Juango.natural_key_dependencies(::Type{DfrExternalDependency}) = ["fixtures_regress.dfrbook"]

Base.string(b::DfrBook) = "$(b.name) by $(b.author.name) (available at $(join([s.name for s in collect(b.stores)], ", ")))"

@model struct DfrParent
    name = CharField(max_length = 10)
    Meta(table = "dfr_parent", app_label = "fixtures_regress", ordering = [:id])
end
@model struct DfrChild <: DfrParent
    data = CharField(max_length = 10)
    Meta(table = "dfr_child", app_label = "fixtures_regress")
end
@model struct DfrNKChild <: DfrParent
    data = CharField(max_length = 10, unique = true)
    Meta(table = "dfr_nkchild", app_label = "fixtures_regress")
end
Juango.natural_key(o::DfrNKChild) = (o.data,)
Juango.get_by_natural_key(::Type{DfrNKChild}, data) = get(DfrNKChild; data)
@model struct DfrRefToNKChild
    text = CharField(max_length = 10)
    nk_fk = ForeignKey(DfrNKChild; on_delete = :CASCADE, related_name = :ref_fks)
    nk_m2m = ManyToManyField(DfrNKChild; related_name = :ref_m2ms)
    Meta(table = "dfr_reftonkchild", app_label = "fixtures_regress")
end
@model struct DfrNaturalKeyWithFKDependency
    name = CharField(max_length = 255)
    author = ForeignKey(DfrPerson; on_delete = :CASCADE)
    Meta(table = "dfr_naturalkeywithfkdependency", app_label = "fixtures_regress", unique_together = [(:name, :author)])
end
Juango.natural_key(o::DfrNaturalKeyWithFKDependency) = (o.name, Juango.natural_key(o.author)...)
Juango.get_by_natural_key(::Type{DfrNaturalKeyWithFKDependency}, name, author) = get(DfrNaturalKeyWithFKDependency; name, author__name = author)
Juango.natural_key_dependencies(::Type{DfrNaturalKeyWithFKDependency}) = ["fixtures_regress.dfrperson"]
@model struct DfrThingy
    name = CharField(max_length = 255)
    Meta(table = "dfr_thingy", app_label = "fixtures_regress")
end
# BaseNKModel's subclasses: a unique `data`, its natural key
@model struct DfrM2MSimpleB
    data = CharField(max_length = 20, unique = true)
    Meta(table = "dfr_m2msimpleb", app_label = "fixtures_regress")
end
@model struct DfrM2MSimpleA
    data = CharField(max_length = 20, unique = true)
    b_set = ManyToManyField(DfrM2MSimpleB)
    Meta(table = "dfr_m2msimplea", app_label = "fixtures_regress")
end
@model struct DfrM2MSimpleCircularA
    data = CharField(max_length = 20, unique = true)
    b_set = ManyToManyField(:DfrM2MSimpleCircularB)
    Meta(table = "dfr_m2msimplecirculara", app_label = "fixtures_regress")
end
@model struct DfrM2MSimpleCircularB
    data = CharField(max_length = 20, unique = true)
    a_set = ManyToManyField(DfrM2MSimpleCircularA)
    Meta(table = "dfr_m2msimplecircularb", app_label = "fixtures_regress")
end
@model struct DfrM2MComplexB
    data = CharField(max_length = 20, unique = true)
    Meta(table = "dfr_m2mcomplexb", app_label = "fixtures_regress")
end
@model struct DfrM2MComplexA
    data = CharField(max_length = 20, unique = true)
    b_set = ManyToManyField(DfrM2MComplexB; through = :DfrM2MThroughAB)
    Meta(table = "dfr_m2mcomplexa", app_label = "fixtures_regress")
end
@model struct DfrM2MThroughAB
    data = CharField(max_length = 20, unique = true)
    a = ForeignKey(DfrM2MComplexA; on_delete = :CASCADE)
    b = ForeignKey(DfrM2MComplexB; on_delete = :CASCADE)
    Meta(table = "dfr_m2mthroughab", app_label = "fixtures_regress")
end
@model struct DfrM2MComplexCircular1A
    data = CharField(max_length = 20, unique = true)
    b_set = ManyToManyField(:DfrM2MComplexCircular1B; through = :DfrM2MCircular1ThroughAB)
    Meta(table = "dfr_m2mcc1a", app_label = "fixtures_regress")
end
@model struct DfrM2MComplexCircular1B
    data = CharField(max_length = 20, unique = true)
    c_set = ManyToManyField(:DfrM2MComplexCircular1C; through = :DfrM2MCircular1ThroughBC)
    Meta(table = "dfr_m2mcc1b", app_label = "fixtures_regress")
end
@model struct DfrM2MComplexCircular1C
    data = CharField(max_length = 20, unique = true)
    a_set = ManyToManyField(DfrM2MComplexCircular1A; through = :DfrM2MCircular1ThroughCA)
    Meta(table = "dfr_m2mcc1c", app_label = "fixtures_regress")
end
@model struct DfrM2MCircular1ThroughAB
    data = CharField(max_length = 20, unique = true)
    a = ForeignKey(DfrM2MComplexCircular1A; on_delete = :CASCADE)
    b = ForeignKey(DfrM2MComplexCircular1B; on_delete = :CASCADE)
    Meta(table = "dfr_m2mc1tab", app_label = "fixtures_regress")
end
@model struct DfrM2MCircular1ThroughBC
    data = CharField(max_length = 20, unique = true)
    b = ForeignKey(DfrM2MComplexCircular1B; on_delete = :CASCADE)
    c = ForeignKey(DfrM2MComplexCircular1C; on_delete = :CASCADE)
    Meta(table = "dfr_m2mc1tbc", app_label = "fixtures_regress")
end
@model struct DfrM2MCircular1ThroughCA
    data = CharField(max_length = 20, unique = true)
    c = ForeignKey(DfrM2MComplexCircular1C; on_delete = :CASCADE)
    a = ForeignKey(DfrM2MComplexCircular1A; on_delete = :CASCADE)
    Meta(table = "dfr_m2mc1tca", app_label = "fixtures_regress")
end
@model struct DfrM2MComplexCircular2A
    data = CharField(max_length = 20, unique = true)
    b_set = ManyToManyField(:DfrM2MComplexCircular2B; through = :DfrM2MCircular2ThroughAB)
    Meta(table = "dfr_m2mcc2a", app_label = "fixtures_regress")
end
@model struct DfrM2MComplexCircular2B
    data = CharField(max_length = 20, unique = true)
    Meta(table = "dfr_m2mcc2b", app_label = "fixtures_regress")
end
@model struct DfrM2MCircular2ThroughAB
    data = CharField(max_length = 20, unique = true)
    a = ForeignKey(DfrM2MComplexCircular2A; on_delete = :CASCADE)
    b = ForeignKey(DfrM2MComplexCircular2B; on_delete = :CASCADE)
    Meta(table = "dfr_m2mc2tab", app_label = "fixtures_regress")
end
for T in (DfrM2MSimpleA, DfrM2MSimpleB, DfrM2MSimpleCircularA, DfrM2MSimpleCircularB, DfrM2MComplexA, DfrM2MComplexB,
          DfrM2MThroughAB, DfrM2MComplexCircular1A, DfrM2MComplexCircular1B, DfrM2MComplexCircular1C, DfrM2MCircular1ThroughAB,
          DfrM2MCircular1ThroughBC, DfrM2MCircular1ThroughCA, DfrM2MComplexCircular2A, DfrM2MComplexCircular2B, DfrM2MCircular2ThroughAB)
    @eval Juango.natural_key(o::$T) = (o.data,)
    @eval Juango.get_by_natural_key(::Type{$T}, data) = get($T; data)
end
# (faked, for a circularity)
Juango.natural_key_dependencies(::Type{DfrM2MComplexCircular2B}) = ["fixtures_regress.dfrm2mcomplexcircular2a"]

redirect_stdout(devnull) do
    ms = Any[DfrAnimal, DfrAbsolute, DfrStore, DfrPerson, DfrBook, through(DfrBook, :stores), DfrM2MToSelf, through(DfrM2MToSelf, :parent),
             DfrParent, DfrChild, DfrNKChild, DfrRefToNKChild, through(DfrRefToNKChild, :nk_m2m), DfrNaturalKeyWithFKDependency, DfrThingy,
             DfrM2MSimpleB, DfrM2MSimpleA, through(DfrM2MSimpleA, :b_set)]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

# Django's fixture directories (test/fixtures_regress), their labels rewritten for these models
const DFR_DIR = joinpath(@__DIR__, "fixtures_regress")
dfr_fx(sub = "fixtures") = joinpath(DFR_DIR, sub)

@testset "django fixtures_regress: TestFixtures" begin
  override_settings(FIXTURE_DIRS = [dfr_fx()]) do
    port_block() do
        # test_duplicate_pk: the sequence moves past the loaded ids
        loaddata("sequence")
        a = create(DfrAnimal; name = "Platypus", latin_name = "Ornithorhynchus anatinus", count = 2, weight = 2.2)
        @test a.id > 1
    end
    # test_loaddata_not_found_fields_not_ignore: refused by default, as Django's (and with ignorenonexistent = false)
    for fx in ("sequence_extra", "sequence_extra_jsonl", "sequence_extra_yaml")
        port_block() do
            @test_throws Juango.DeserializationError loaddata(fx)
            @test_throws Juango.DeserializationError loaddata(fx; ignorenonexistent = false)
        end
    end
    # (an unknown field alone is refused too, saying which)
    port_block() do
        js = """[{"pk": 1, "model": "fixtures_regress.dfranimal", "fields": {"name": "x", "extra_name": "y", "latin_name": "z", "count": 1, "weight": 1.0}}]"""
        @test (try Juango.deserialize(:json, js); false catch e; e isa Juango.DeserializationError && occursin("extra_name", sprint(showerror, e)) end)
        @test length(collect(Juango.deserialize(:json, js; ignorenonexistent = true))) == 1
    end
    # test_loaddata_not_found_fields_ignore / ..._xml / ..._jsonl / ..._yaml
    for (fx, name) in (("sequence_extra", "Lion"), ("sequence_extra_xml", "Wolf"), ("sequence_extra_jsonl", "Eagle"), ("sequence_extra_yaml", "Cat"))
        port_block() do
            loaddata(fx; ignorenonexistent = true)
            @test first(objects(DfrAnimal)).name == name
        end
    end
    port_block() do
        # test_loaddata_empty_lines_jsonl
        loaddata("sequence_empty_lines_jsonl")
        @test first(objects(DfrAnimal)).name == "Eagle"
        # test_absolute_path / test_path_containing_dots
        loaddata(joinpath(dfr_fx(), "absolute.json"))
        @test count(objects(DfrAbsolute)) == 1
        loaddata("path.containing.dots.json")
        @test count(objects(DfrAbsolute)) == 1
    end
    port_block() do
        # test_relative_path_in_fixture_dirs
        override_settings(FIXTURE_DIRS = [dfr_fx("fixtures_1")]) do
            loaddata(joinpath("inner", "absolute.json"))
        end
        @test count(objects(DfrAbsolute)) == 1
    end
    # test_unknown_format
    @test_throws "Problem installing fixture 'bad_fix.ture1': unkn is not a known serialization format." loaddata("bad_fix.ture1.unkn")
    # test_invalid_data / test_invalid_data_no_ext / test_empty / test_error_message: warnings, not errors
    msg = "No fixture data found for 'bad_fixture2'. (File format may be invalid.)"
    port_block() do
        @test_logs (:warn, msg) loaddata("bad_fixture2.xml")
        @test_logs (:warn, msg) loaddata("bad_fixture2")
        @test_logs (:warn, "No fixture data found for 'empty'. (File format may be invalid.)") loaddata("empty")
    end
    port_block() do
        # test_loaddata_works_when_fixture_has_forward_refs
        loaddata("forward_ref.json")
        @test first(objects(DfrBook)).id == 1 && first(objects(DfrPerson)).id == 4
    end
    port_block() do
        # test_loaddata_raises_error_when_fixture_has_invalid_foreign_key
        @test_throws "Problem installing fixture" loaddata("forward_ref_bad_data.json")
    end
    port_block() do
        # test_loaddata_forward_refs_split_fixtures
        override_settings(FIXTURE_DIRS = [dfr_fx("fixtures_1"), dfr_fx("fixtures_2")]) do
            loaddata("forward_ref_1.json", "forward_ref_2.json")
        end
        @test first(objects(DfrBook)).id == 1 && first(objects(DfrPerson)).id == 4
    end
    port_block() do
        # test_loaddata_with_m2m_to_self
        loaddata("m2mtoself.json")
        @test count(objects(DfrM2MToSelf)) == 1
    end
  end
end

@testset "django fixtures_regress: NaturalKeyFixtureTests (dependency sorting)" begin
    sd = Juango.sort_dependencies
    for order in ([DfrBook, DfrPerson, DfrStore], [DfrBook, DfrStore, DfrPerson], [DfrStore, DfrBook, DfrPerson],
                  [DfrStore, DfrPerson, DfrBook], [DfrPerson, DfrBook, DfrStore], [DfrPerson, DfrStore, DfrBook])
        @test sd(order) == [DfrStore, DfrPerson, DfrBook]                       # test_dependency_sorting ... _6
    end
    @test sd([DfrPerson, DfrCircle1, DfrStore, DfrBook]) == [DfrCircle1, DfrStore, DfrPerson, DfrBook]     # test_dependency_sorting_dangling
    c12 = "Can't resolve dependencies for fixtures_regress.DfrCircle1, fixtures_regress.DfrCircle2 in serialized app list."
    @test_throws c12 sd([DfrPerson, DfrCircle2, DfrCircle1, DfrStore, DfrBook])          # test_dependency_sorting_tight_circular
    @test_throws c12 sd([DfrCircle1, DfrBook, DfrCircle2])                               # ..._tight_circular_2
    @test_throws "Can't resolve dependencies for fixtures_regress.DfrCircle3 in serialized app list." sd([DfrBook, DfrCircle3])
    @test_throws "Can't resolve dependencies for fixtures_regress.DfrCircle1, fixtures_regress.DfrCircle2, fixtures_regress.DfrCircle3 in serialized app list." sd([DfrPerson, DfrCircle2, DfrCircle1, DfrCircle3, DfrStore, DfrBook])
    @test sd([DfrPerson, DfrExternalDependency, DfrBook]) == [DfrPerson, DfrBook, DfrExternalDependency]   # test_dependency_sorting_normal
    @test length(sd([DfrCircle1, DfrCircle2]; allow_cycles = true)) == 2
end

@testset "django fixtures_regress: NaturalKeyFixtureTests" begin
  override_settings(FIXTURE_DIRS = [dfr_fx()]) do
    port_block() do                                                                           # test_nk_deserialize
        loaddata("model-inheritance.json"); loaddata("nk-inheritance.json")
        @test get(DfrNKChild; pk = 1).data == "apple"
        @test get(DfrRefToNKChild; pk = 1).nk_fk.data == "apple"
    end
    port_block() do                                                                           # test_nk_deserialize_xml
        loaddata("model-inheritance.json"); loaddata("nk-inheritance.json"); loaddata("nk-inheritance2.xml")
        @test get(DfrNKChild; pk = 2).data == "banana"
        @test get(DfrRefToNKChild; pk = 2).nk_fk.data == "apple"
        @test sort([c.data for c in collect(get(DfrRefToNKChild; pk = 2).nk_m2m)]) == ["apple", "banana"]
    end
    port_block() do                                                                           # test_nk_on_serialize
        loaddata("forward_ref_lookup.json")
        out = dumpdata("fixtures_regress.dfrbook", "fixtures_regress.dfrperson", "fixtures_regress.dfrstore";
                       natural_foreign = true, natural_primary = true)
        assert_json_equal(out, """
            [{"fields": {"main": null, "name": "Amazon"}, "model": "fixtures_regress.dfrstore"},
             {"fields": {"main": null, "name": "Borders"}, "model": "fixtures_regress.dfrstore"},
             {"fields": {"name": "Neal Stephenson"}, "model": "fixtures_regress.dfrperson"},
             {"pk": 1, "model": "fixtures_regress.dfrbook",
              "fields": {"stores": [["Amazon"], ["Borders"]], "name": "Cryptonomicon", "author": ["Neal Stephenson"]}}]""")
    end
    port_block() do                                                                           # test_normal_pk
        loaddata("non_natural_1.json"); loaddata("forward_ref_lookup.json"); loaddata("non_natural_2.xml")
        @test [string(b) for b in objects(DfrBook)] == [
            "Cryptonomicon by Neal Stephenson (available at Amazon, Borders)",
            "Ender's Game by Orson Scott Card (available at Collins Bookstore)",
            "Permutation City by Greg Egan (available at Angus and Robertson)"]
    end
    port_block() do                                                                           # NaturalKeyFixtureOnOtherDatabaseTests
        loaddata("nk_with_foreign_key.json")                                                  # (on the default database)
        o = only(collect(objects(DfrNaturalKeyWithFKDependency)))
        @test o.name == "The Lord of the Rings" && o.author.name == "J.R.R. Tolkien"
    end
    # TestTicket11101: fixtures can be rolled back
    port_block() do
        atomic() do
            loaddata("thingy.json")
            @test count(objects(DfrThingy)) == 1
            set_rollback!(true)
        end
        @test count(objects(DfrThingy)) == 0
    end
  end
end

@testset "django fixtures_regress: M2MNaturalKeyFixtureTests" begin
    sd = Juango.sort_dependencies
    @test sd([DfrM2MSimpleA, DfrM2MSimpleB]) == [DfrM2MSimpleB, DfrM2MSimpleA]                   # test_dependency_sorting_m2m_simple
    @test_throws "Can't resolve dependencies for fixtures_regress.DfrM2MSimpleCircularA, fixtures_regress.DfrM2MSimpleCircularB in serialized app list." sd([DfrM2MSimpleCircularA, DfrM2MSimpleCircularB])
    @test last(sd([DfrM2MComplexA, DfrM2MComplexB, DfrM2MThroughAB])) == DfrM2MThroughAB          # test_dependency_sorting_m2m_complex
    A, B, C = DfrM2MComplexCircular1A, DfrM2MComplexCircular1B, DfrM2MComplexCircular1C           # ..._complex_circular_1
    AtoB, BtoC, CtoA = DfrM2MCircular1ThroughAB, DfrM2MCircular1ThroughBC, DfrM2MCircular1ThroughCA
    r = sd([A, B, C, AtoB, BtoC, CtoA])
    @test r[1:3] == [A, B, C] && r[4:end] == [AtoB, BtoC, CtoA]
    r = sd([DfrM2MComplexCircular2A, DfrM2MComplexCircular2B, DfrM2MCircular2ThroughAB])          # ..._complex_circular_2
    @test r[1:2] == [DfrM2MComplexCircular2A, DfrM2MComplexCircular2B] && r[3:end] == [DfrM2MCircular2ThroughAB]
    port_block() do                                                                           # test_dump_and_load_m2m_simple
        a = create(DfrM2MSimpleA; data = "a")
        b1, b2 = create(DfrM2MSimpleB; data = "b1"), create(DfrM2MSimpleB; data = "b2")
        add!(a.b_set, b1); add!(a.b_set, b2)
        out = dumpdata("fixtures_regress.dfrm2msimplea", "fixtures_regress.dfrm2msimpleb"; natural_foreign = true)
        for T in (DfrM2MSimpleA, DfrM2MSimpleB); delete!(objects(T)); end
        foreach(save!, Juango.deserialize(:json, out))
        new_a = Juango.get_by_natural_key(DfrM2MSimpleA, "a")
        @test sort([x.id for x in collect(new_a.b_set)]) == sort([b1.id, b2.id])
    end
end

@testset "fixtures: a loaded object's many-to-many values send m2m_changed with raw = true (Django's set_base(raw=True))" begin
    port_block() do
        p = create(DfrPerson; name = "Neal Stephenson")
        s = create(DfrStore; name = "Amazon")
        b = create(DfrBook; name = "Cryptonomicon", author = p)
        add!(b.stores, s)
        out = Juango.serialize(:json, [b])
        clear!(b.stores)
        raws = Any[]
        rec = (sender; action = nothing, raw = :missing, kw...) -> (push!(raws, (action, raw)); nothing)
        Juango.connect!(Juango.m2m_changed, rec; sender = Juango.through(DfrBook, :stores), dispatch_uid = "dfr_m2m_raw")
        try
            foreach(save!, Juango.deserialize(:json, out))
        finally
            Juango.disconnect!(Juango.m2m_changed; dispatch_uid = "dfr_m2m_raw", sender = Juango.through(DfrBook, :stores))
        end
        @test [x.id for x in collect(b.stores)] == [s.id]
        @test !isempty(raws) && all(r -> r[2] === true, raws)
    end
end
