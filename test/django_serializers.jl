# Django's serializer and fixture tests, ported (#227): tests/serializers (SerializersTestBase run for
# each format, the JSON deserializer's errors, natural keys) and tests/fixtures (FixtureLoadingTests).
# julia --project=test test/django_serializers.jl   (see setup.jl)
#
# Juango ignores fields a fixture names that its model lacks (Django: FieldDoesNotExist unless
# --ignorenonexistent). Fixtures may be gzip, zip, bz2, lzma or xz compressed. Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DseCategory
    name = CharField(max_length = 20)
    Meta(table = "dse_category", app_label = "serializers", ordering = ["name"])
end
@model struct DseAuthor
    name = CharField(max_length = 20)
    Meta(table = "dse_author", app_label = "serializers", ordering = ["name"])
end
@model struct DseArticle
    author = ForeignKey(DseAuthor; on_delete = :CASCADE)
    headline = CharField(max_length = 50)
    pub_date = DateTimeField()
    categories = ManyToManyField(DseCategory; blank = true)
    Meta(table = "dse_article", app_label = "serializers", ordering = ["pub_date"])
end
@model struct DseScore
    score = FloatField()
    Meta(table = "dse_score", app_label = "serializers")
end
@model struct DsePlayer
    name = CharField(max_length = 50)
    rank = IntegerField()
    Meta(table = "dse_player", app_label = "serializers")
end
@model struct DsePerson          # with a natural key
    name = CharField(max_length = 50, unique = true)
    Meta(table = "dse_person", app_label = "serializers")
end
@model struct DseBook
    title = CharField(max_length = 50)
    writer = ForeignKey(DsePerson; on_delete = :CASCADE)
    Meta(table = "dse_book", app_label = "serializers")
end
@model struct DseSpy           # with a default queryset that hides some (Django's SpyManager)
    name = CharField(max_length = 50)
    cover_blown = BooleanField(default = false)
    Meta(table = "dse_spy", app_label = "serializers")
end
Juango.default_queryset(::Type{DseSpy}) = filter(base_objects(DseSpy); cover_blown = false)
Juango.natural_key(p::DsePerson) = (p.name,)
Juango.get_by_natural_key(::Type{DsePerson}, name) = get(DsePerson; name = name)
const DSE_MODELS = [DseCategory, DseAuthor, DseArticle, through(DseArticle, :categories), DseScore, DsePlayer, DsePerson, DseBook, DseSpy]
redirect_stdout(devnull) do
    Juango.sync_models!(DSE_MODELS); append!(PORT_MODELS, DSE_MODELS)
end
dse_label(T) = Juango.serial_label(T)

function dse_setup()
    sports, music = save!(DseCategory(name = "Sports")), save!(DseCategory(name = "Music"))
    op_ed = save!(DseCategory(name = "Op-Ed"))
    joe, jane = save!(DseAuthor(name = "Joe")), save!(DseAuthor(name = "Jane"))
    a1 = save!(DseArticle(author = jane, headline = "Poker has no place on ESPN", pub_date = DateTime(2006, 6, 16, 11, 0)))
    add!(a1.categories, sports, op_ed)
    a2 = save!(DseArticle(author = joe, headline = "Time to reform copyright", pub_date = DateTime(2006, 6, 16, 13, 0, 11, 345)))
    add!(a2.categories, music, op_ed)
    (; sports, music, op_ed, joe, jane, a1, a2)
end

@testset "django serializers: SerializersTestBase ($fmt)" for fmt in (:json, :jsonl, :yaml, :xml)
    port_block() do
        o = dse_setup()
        s = serialize(fmt, objects(DseArticle))                                           # test_serialize
        objs = deserialize(fmt, s)
        @test length(objs) == 2 && all(d -> d.object isa DseArticle, objs)
        @test objs[1].object.headline == "Poker has no place on ESPN" && objs[1].object.author_id == o.jane.id
        @test sort(objs[1].m2m[:categories]) == sort([o.sports.id, o.op_ed.id])
        @test objs[2].object.pub_date == DateTime(2006, 6, 16, 13, 0, 11, 345)            # (milliseconds kept)
        s = serialize(fmt, objects(DseArticle); fields = [:headline, :pub_date])          # test_serialize_specific_fields
        d = only(filter(x -> x.object.id == o.a1.id, deserialize(fmt, s)))
        @test d.object.headline == "Poker has no place on ESPN" && d.object.author_id === nothing && isempty(d.m2m)
        s = serialize(fmt, filter(objects(DseArticle); id = o.a1.id))                     # test_altering_serialized_output
        s = replace(s, "Poker has no place on ESPN" => "Poker has no place on television")
        foreach(save!, deserialize(fmt, s))
        @test get(DseArticle; id = o.a1.id).headline == "Poker has no place on television"
        @test count(get(DseArticle; id = o.a1.id).categories) == 2
        art = save!(DseArticle(author = o.joe, headline = "Iñtërnâtiônàlizætiøn: ½ & <b>", pub_date = DateTime(2006, 1, 1)))   # test_serialize_unicode_roundtrip
        d = only(deserialize(fmt, serialize(fmt, [art])))
        @test d.object.headline == "Iñtërnâtiônàlizætiøn: ½ & <b>"
        d = only(deserialize(fmt, serialize(fmt, [DseCategory(name = "Reference")])))     # test_serialize_with_null_pk
        @test d.object.id === nothing && d.object.name == "Reference"
        save!(d)
        @test d.object.id !== nothing && exists(filter(objects(DseCategory); name = "Reference"))
        sc = save!(DseScore(score = 3.4))                                                 # test_float_serialization
        @test only(deserialize(fmt, serialize(fmt, [sc]))).object.score == 3.4
        old = save!(DseArticle(author = o.joe, headline = "Nobody remembers the early years", pub_date = DateTime(1, 2, 3, 4, 5, 6)))   # test_pre_1000ad_date
        s = serialize(fmt, [old])
        @test only(deserialize(fmt, s)).object.pub_date == DateTime(1, 2, 3, 4, 5, 6)
    end
end

@testset "django serializers: JSON details" begin
    port_block() do
        o = dse_setup()
        s = serialize(:json, [o.a1])                                                       # test_deterministic_mapping_ordering
        @test occursin(r"^\[\{\"model\":\"[^\"]+\",\"pk\":\d+,\"fields\":\{\"author\":\d+,\"headline\":", s)
        @test findfirst("\"pub_date\"", s)[1] < findfirst("\"categories\"", s)[1]
        s = """[{"model": "$(dse_label(DseCategory))", "fields": {"name": "Reference"}}]"""   # test_pkless_serialized_strings
        d = only(deserialize(:json, s))
        @test d.object.id === nothing
        save!(d)
        @test d.object.id !== nothing
        e = try deserialize(:json, """[{"pk": 1}""") catch e; e end                       # test_json_deserializer_exception
        @test e isa Juango.DeserializationError
        e = try deserialize(:json, """[{"pk": 1, "model": "serializers.nonexistent", "fields": {}}]""") catch e; e end
        @test e isa Juango.DeserializationError && e.msg == "Invalid model identifier: 'serializers.nonexistent'"
        e = try deserialize(:json, """[{"pk": 1, "model": "$(dse_label(DsePlayer))", "fields": {"name": "Bob", "rank": "invalidint"}}]""") catch e; e end
        @test e isa Juango.DeserializationError && occursin("($(dse_label(DsePlayer)):pk=1) field_value was 'invalidint'", e.msg)   # test_helpful_error_message_invalid_field
        e = try deserialize(:json, """[{"pk": 1, "model": "$(dse_label(DseArticle))", "fields": {"author": "nonexistent", "headline": "x", "pub_date": "2006-06-16T11:00:00"}}]""") catch e; e end
        @test e isa Juango.DeserializationError && occursin("field_value was 'nonexistent'", e.msg)   # test_helpful_error_message_for_foreign_keys
        @test_throws Juango.DeserializationError deserialize(:json, """{"model": "x"}""")    # (not a list)

        ann = save!(DsePerson(name = "Ann"))                                              # natural keys: test_natural_key_dependencies
        b = save!(DseBook(title = "Ann's book", writer = ann))
        s = serialize(:json, [ann, b]; natural_foreign = true, natural_primary = true)
        items = JSON.parse(s)
        @test !haskey(items[1], "pk") && items[2]["fields"]["writer"] == ["Ann"]
        delete!(b)
        foreach(save!, deserialize(:json, s))                                             # (Ann is found by her name, not added twice)
        @test count(objects(DsePerson)) == 1 && get(DseBook; title = "Ann's book").writer_id == ann.id
    end
end

@testset "django serializers: YAML and XML as Django writes and reads them (#601)" begin
    port_block() do
        o = dse_setup()
        cat_, art = dse_label(DseCategory), dse_label(DseArticle)
        # YamlSerializerTestCase.mapping_ordering_str (PyYAML 5.1+: block lists; a datetime is a YAML timestamp)
        @test serialize(:yaml, [o.a1]) == join(["- model: $art", "  pk: $(o.a1.id)", "  fields:", "    author: $(o.jane.id)",
                                                "    headline: Poker has no place on ESPN", "    pub_date: 2006-06-16 11:00:00",
                                                "    categories:", "    - $(o.op_ed.id)", "    - $(o.sports.id)", ""], "\n")    # (in Category's ordering, by name)
        @test occursin("    pub_date: 2006-06-16 13:00:11.345000\n", serialize(:yaml, [o.a2]))      # (as Python's isoformat)
        # YamlSerializerTestCase.pkless_str
        @test serialize(:yaml, [DseCategory(name = "Reference")]) == "- model: $cat_\n  pk: null\n  fields:\n    name: Reference\n"
        d = only(deserialize(:yaml, "- model: $cat_\n  fields:\n    name: Non-fiction"))
        @test d.object.id === nothing && d.object.name == "Non-fiction"
        # strings YAML would read as something else are quoted, as PyYAML's
        for name in ("yes", "123", "1.5", "null", "", "a: b", "10:00:00", "2006-06-16", "it's", "two\nlines", "#x", "~")
            y = serialize(:yaml, [DseCategory(name = name)])
            @test only(deserialize(:yaml, y)).object.name == name
        end
        @test occursin("name: 'yes'\n", serialize(:yaml, [DseCategory(name = "yes")])) && occursin("name: it's\n", serialize(:yaml, [DseCategory(name = "it's")])) &&
              occursin("name: '''It''s'\n", serialize(:yaml, [DseCategory(name = "'It's")]))
        # a timestamp with an offset keeps it (YAML.jl's own DateTime would drop it)
        d = only(deserialize(:yaml, "- model: $art\n  fields:\n    headline: x\n    pub_date: 2006-06-16 11:00:00\n    author: $(o.joe.id)\n"))
        @test d.object.pub_date == DateTime(2006, 6, 16, 11)
        @test_throws Juango.DeserializationError deserialize(:yaml, "{")                       # test_yaml_deserializer_exception
        # XmlSerializerTestCase.test_no_dtd: a DTD is refused (no entity expansion, no external entities)
        xml = """<?xml version="1.0" standalone="no"?><!DOCTYPE example SYSTEM "http://example.com/example.dtd">"""
        @test_throws Juango.DeserializationError deserialize(:xml, xml)
        bomb = """<?xml version="1.0"?><!DOCTYPE d [<!ENTITY a "aaaaaaaaaa"><!ENTITY b "&a;&a;&a;&a;&a;&a;&a;&a;&a;&a;">]>
            <django-objects version="1.0"><object model="$cat_"><field name="name" type="CharField">&b;</field></object></django-objects>"""
        e = try deserialize(:xml, bomb) catch e; e end
        @test e isa Juango.DeserializationError && occursin("DTD", e.msg)
        @test_throws Juango.DeserializationError deserialize(:xml, "<django-objects><object></django-objects>")   # (not well-formed)
        # an XML fixture in another encoding than UTF-8: ISO-8859-1 is read, others refused
        latin = String(UInt8[codeunits("""<?xml version="1.0" encoding="ISO-8859-1"?><django-objects version="1.0"><object model="$cat_"><field name="name" type="CharField">caf""")...,
                             0xe9, codeunits("</field></object></django-objects>")...])
        @test only(deserialize(:xml, latin)).object.name == "café"
        @test_throws Juango.DeserializationError deserialize(:xml, """<?xml version="1.0" encoding="UTF-7"?><django-objects version="1.0"/>""")
    end
end

@testset "django fixtures: FixtureLoadingTests" begin
    dir = mktempdir()
    cat_, art, auth, cats = dse_label(DseCategory), dse_label(DseArticle), dse_label(DseAuthor), dse_label(through(DseArticle, :categories))
    write(joinpath(dir, "fixture1.json"), """[
        {"model": "$cat_", "pk": 1, "fields": {"name": "News Stories"}},
        {"model": "$auth", "pk": 1, "fields": {"name": "Writer"}},
        {"model": "$art", "pk": 2, "fields": {"author": 1, "headline": "Poker has no place on ESPN", "pub_date": "2006-06-16T12:00:00", "categories": [1]}},
        {"model": "$art", "pk": 3, "fields": {"author": 1, "headline": "Time to reform copyright", "pub_date": "2006-06-16T13:00:00", "categories": []}}]""")
    write(joinpath(dir, "fixture2.yaml"), """
        - model: $art
          pk: 4
          fields: {author: 1, headline: Django conquers world!, pub_date: '2006-06-16T15:00:00'}
        """)
    write(joinpath(dir, "fixture3.json"), "[]"); write(joinpath(dir, "fixture3.xml"), """<?xml version="1.0" encoding="utf-8"?><django-objects version="1.0"></django-objects>""")
    write(joinpath(dir, "bad.json"), """[{"model": "$art", "pk": 9, "fields": {"author": 1, "headline": "x", "pub_date": "not a date"}}]""")
    old = get(settings, :FIXTURE_DIRS, String[])
    configure!(FIXTURE_DIRS = [dir])
    try
        port_block() do
            @test loaddata("fixture1") == 4                                               # test_loading_and_dumping
            @test [a.headline for a in objects(DseArticle)] == ["Poker has no place on ESPN", "Time to reform copyright"]
            @test [c.name for c in get(DseArticle; id = 2).categories] == ["News Stories"]
            dumped = dumpdata(dse_label(DseCategory))
            @test dumped == """[{"model":"$cat_","pk":1,"fields":{"name":"News Stories"}}]"""
            @test dumpdata(art; primary_keys = [2]) |> JSON.parse |> x -> [d["pk"] for d in x] == [2]   # test_dumpdata_with_pks
            @test dumpdata(art; primary_keys = [2, 3]) |> JSON.parse |> x -> [d["pk"] for d in x] == [2, 3]
            e = try dumpdata(art, cat_; primary_keys = [2]) catch e; e end
            @test e isa ArgumentError && occursin("only use primary_keys with one model", e.msg)
            names = [d["model"] for d in JSON.parse(dumpdata(lowercase(Juango.modelmeta(DseArticle).app); exclude = [art, cats]))]   # test_dumpdata_with_excludes
            @test !(art in names) && cat_ in names && auth in names
            @test loaddata("fixture2") == 1 && get(DseArticle; id = 4).headline == "Django conquers world!"   # (a YAML fixture)
            # test_compressed_loading_gzip / test_compress_format_loading / test_compressed_specified_loading: a gzipped
            # fixture, by its name with or without the format and the compression
            gz(s) = transcode(Juango.CodecZlib.GzipCompressor, Vector{UInt8}(s))
            write(joinpath(dir, "fixture5.json.gz"), gz("""[{"model": "$art", "pk": 5, "fields": {"author": 1,
                "headline": "WoW subscribers now outnumber readers", "pub_date": "2006-06-16T16:00:00"}}]"""))
            @test loaddata("fixture5.json.gz") == 1 && get(DseArticle; id = 5).headline == "WoW subscribers now outnumber readers"
            @test loaddata("fixture5.json") == 1 && loaddata("fixture5") == 1
            # test_compressed_loading / test_compressed_specified_loading (zip, #305): a zip of one file, by fixture5.json.zip
            # or fixture5.zip; and the name fixture5 is then ambiguous (test_ambiguous_compressed_fixture)
            fx5 = """[{"model": "$art", "pk": 5, "fields": {"author": 1, "headline": "Zipped", "pub_date": "2006-06-16T16:00:00"}}]"""
            write(joinpath(dir, "fixture5.json.zip"), Juango.zip_bytes([("fixture5.json", Vector{UInt8}(fx5))]; deflate = true))
            @test loaddata("fixture5.json.zip") == 1 && get(DseArticle; id = 5).headline == "Zipped"
            @test loaddata("fixture5.zip") == 1
            e = try loaddata("fixture5") catch e; e end
            @test e isa ArgumentError && occursin("Multiple fixtures named 'fixture5'", e.msg)
            write(joinpath(dir, "fixture7.json.zip"), Juango.zip_bytes([("a.json", Vector{UInt8}("[]")), ("b.json", Vector{UInt8}("[]"))]))
            e = try loaddata("fixture7") catch e; e end
            @test e isa ArgumentError && occursin("Zip-compressed fixtures must contain one file.", e.msg)
            rm(joinpath(dir, "fixture5.json.zip")); rm(joinpath(dir, "fixture7.json.zip"))
            # test_compressed_loading_bz2 / _lzma / _xz (#305: through the bzip2 and xz programs), and
            # test_dumpdata_with_file_gzip_output / _bz2_ / _lzma_ / _xz_ / _zip_output: dumpdata writes them compressed
            for z in (".gz", ".zip", ".bz2", ".lzma", ".xz")
                z in (".gz", ".zip") || Sys.which(z == ".bz2" ? "bzip2" : "xz") !== nothing || continue
                out = joinpath(dir, "dumped.json" * z)
                s_ = dumpdata(art; output = out)
                @test read(out) != Vector{UInt8}(s_) && Juango.fixture_text(out) == s_
                rm(out)
                f8 = joinpath(dir, "fixture8.json" * z)
                write(f8, Juango.compress_for(f8, Vector{UInt8}("""[{"model": "$art", "pk": 8, "fields": {"author": 1, "headline": "Compressed $z", "pub_date": "2006-06-16T16:00:00"}}]""")))
                @test loaddata("fixture8.json" * z) == 1 && get(DseArticle; id = 8).headline == "Compressed $z"
                @test loaddata("fixture8") == 1            # (found by its bare name too)
                rm(f8)
            end
            write(joinpath(dir, "fixture6.yaml.gz"), gz("""
                - model: $art
                  pk: 6
                  fields: {author: 1, headline: Gzipped YAML, pub_date: '2006-06-16T17:00:00'}
                """))
            @test loaddata("fixture6") == 1 && get(DseArticle; id = 6).headline == "Gzipped YAML"
            # test_ambiguous_compressed_fixture
            write(joinpath(dir, "fixture6.json"), "[]")
            e = try loaddata("fixture6") catch e; e end
            @test e isa ArgumentError && occursin("Multiple fixtures named 'fixture6'", e.msg)
            rm(joinpath(dir, "fixture6.json"))
            new = save!(DseArticle(author = get(DseAuthor; id = 1), headline = "after", pub_date = DateTime(2007)))   # test_db_loading: the sequence moved past the loaded ids
            @test new.id > 4
            n = save!(DseScore(score = 1.0)).id; delete!(objects(DseScore))              # (ids just past the sequence: a collision without the reset)
            write(joinpath(dir, "scores.json"), """[{"model": "$(dse_label(DseScore))", "pk": $(n + 1), "fields": {"score": 1.5}},
                                                    {"model": "$(dse_label(DseScore))", "pk": $(n + 2), "fields": {"score": 2.5}}]""")
            @test loaddata("scores") == 2
            @test save!(DseScore(score = 3.5)).id > n + 2
            e = try loaddata("fixture3") catch e; e end                                   # test_ambiguous_compressed_fixture (here: two formats)
            @test e isa ArgumentError && occursin("Multiple fixtures named 'fixture3'", e.msg)
            e = try loaddata("this_fixture_doesnt_exist") catch e; e end                  # test_loaddata_not_existent_fixture_file
            @test e isa ArgumentError && occursin("No fixture named 'this_fixture_doesnt_exist' found.", e.msg)
            narticles = count(objects(DseArticle))
            e = try loaddata("bad") catch e; e end                                        # test_loaddata_error_message
            @test e isa Juango.DeserializationError && occursin("($art:pk=9) field_value was 'not a date'", e.msg)
            @test count(objects(DseArticle)) == narticles                                 # (nothing from the bad fixture stayed)
        end
        port_block() do
            @test loaddata("fixture1"; exclude = [art]) == 2                              # test_loading_with_exclude_model
            @test !exists(objects(DseArticle)) && exists(objects(DseCategory))
            @test loaddata("fixture1"; exclude = [lowercase(Juango.modelmeta(DseArticle).app)]) == 0   # test_loading_with_exclude_app
            seen = Any[]                                                                  # (fixtures save raw: pre_save/post_save say so)
            h(sender; raw = false, created = nothing, kw...) = push!(seen, (raw, created))
            connect!(pre_save, h; sender = DseCategory); connect!(post_save, h; sender = DseCategory)
            try
                loaddata("fixture1")
                @test seen == [(true, false), (true, false)]                              # (the category was there: an update)
                empty!(seen)
                save!(DseCategory(name = "plain"))
                @test seen == [(false, true), (false, true)]
                empty!(seen)
                foreach(save!, deserialize(:json, """[{"model": "$cat_", "fields": {"name": "pkless"}}]"""))
                @test seen == [(true, true), (true, true)]
            finally
                disconnect!(pre_save, h; sender = DseCategory); disconnect!(post_save, h; sender = DseCategory)
            end
        end
        # the commands' options (#512)
        port_block() do
            cmd_err(args...; kw...) = try call_command(args...; kw...); nothing catch e; e isa CommandError ? e.msg : rethrow() end
            # test_stdin_without_format, test_loading_stdin
            @test cmd_err("loaddata", "-") == "--format must be specified when reading from stdin."
            call_command("loaddata", "--format=json", "-"; stdin = read(joinpath(dir, "fixture1.json"), String))
            @test sort([a.headline for a in objects(DseArticle)]) == ["Poker has no place on ESPN", "Time to reform copyright"]
            xml = serialize(:xml, [DseArticle(id = 5, author = get(DseAuthor; id = 1), headline = "XML identified as leading cause of cancer",
                                              pub_date = DateTime(2006, 6, 16, 16))])
            call_command("loaddata", "--format=xml", "-"; stdin = xml)
            @test get(DseArticle; id = 5).headline == "XML identified as leading cause of cancer"
            # test_dumpdata_with_pks
            out = IOBuffer(); call_command("dumpdata", art, "--pks=2,3"; stdout = out)
            @test [d["pk"] for d in JSON.parse(String(take!(out)))] == [2, 3]
            out = IOBuffer(); call_command("dumpdata", art, "--pks", "2"; stdout = out)
            @test [d["pk"] for d in JSON.parse(String(take!(out)))] == [2]
            for args in ((lowercase(Juango.modelmeta(DseArticle).app),), (), (art, cat_))
                @test cmd_err("dumpdata", args..., "--pks=2,3") == "You can only use --pks option with one model"
            end
            # test_dumpdata_with_filtering_manager: the default queryset, or every row with --all
            paul, alex = save!(DseSpy(name = "Paul")), save!(DseSpy(name = "Alex", cover_blown = true))
            @test [s.id for s in objects(DseSpy)] == [paul.id]
            out = IOBuffer(); call_command("dumpdata", dse_label(DseSpy); stdout = out)
            @test [d["pk"] for d in JSON.parse(String(take!(out)))] == [paul.id]
            out = IOBuffer(); call_command("dumpdata", dse_label(DseSpy), "-a"; stdout = out)
            @test [d["pk"] for d in JSON.parse(String(take!(out)))] == sort([paul.id, alex.id])
            @test length(JSON.parse(dumpdata(dse_label(DseSpy); use_base_manager = true))) == 2
        end
        port_block() do
            cmd_err(args...; kw...) = try call_command(args...; kw...); nothing catch e; e isa CommandError ? e.msg : rethrow() end
            # test_loading_with_exclude_model / _app through the command (-e, repeatable), test_exclude_option_errors
            call_command("loaddata", "fixture1", "-e", art, "--exclude", "auth")
            @test !exists(objects(DseArticle)) && exists(objects(DseCategory))
            @test cmd_err("loaddata", "fixture1", "--exclude=foo_app") == "No installed app with label 'foo_app'."
            @test cmd_err("loaddata", "fixture1", "-e", "serializers.FooModel") == "Unknown model: serializers.FooModel"
            # test_loaddata_app_option: --app looks in that app's fixtures/ only (FIXTURE_DIRS still)
            @test Juango.fixture_dirs("nonexistent_app") == [abspath(dir)]
            @test occursin("No fixture named 'not_here' found.", something(cmd_err("loaddata", "not_here", "--app", "auth"), ""))
            # --ignorenonexistent (-i): fields and models the fixture names that are gone
            write(joinpath(dir, "gone.json"), """[{"model": "$cat_", "pk": 7, "fields": {"name": "Kept", "removed_field": 1}},
                                                  {"model": "serializers.removedmodel", "pk": 1, "fields": {}}]""")
            @test_throws Juango.DeserializationError call_command("loaddata", "gone")
            call_command("loaddata", "gone", "-i")
            @test get(DseCategory; id = 7).name == "Kept"
            rm(joinpath(dir, "gone.json"))
        end
    finally
        configure!(FIXTURE_DIRS = old)
    end
    # not translated: .zip, .bz2, .lzma and .xz fixtures (#305; .gz is above), loaddata --database,
    # the management command's verbosity and progress output, proxy and multi-table inheritance serialization details
end

# (a serializer module of the tests': "csv", one "label,pk,name" line per object, for models with a name)
module DseCsvSerializer
using Juango
serialize(objs; kw...) = join(("$(Juango.serial_label(typeof(o))),$(o.pk),$(o.name)\n" for o in objs))
function deserialize(data; kw...)
    [Dict{String,Any}("model" => m, "pk" => parse(Int, pk), "fields" => Dict{String,Any}("name" => n))
     for (m, pk, n) in (split(l, ',') for l in split(data, '\n') if !isempty(l))]
end
end

@testset "django serializers: SerializerRegistrationTests, SERIALIZATION_MODULES (#518)" begin
    S = Juango
    override_settings(SERIALIZATION_MODULES = Dict("json2" => (serialize = (objs; kw...) -> serialize(:json, objs; kw...),
                                                                deserialize = (data; kw...) -> deserialize(:json, data)))) do
        try
            S.register_serializer("json3", (serialize = (objs; kw...) -> serialize(:json, objs; kw...),))   # test_register
            pub = S.get_public_serializer_formats()
            @test :json3 in pub && :json2 in pub && :xml in pub
            S.unregister_serializer("xml")                                               # test_unregister
            @test !(:xml in S.get_public_serializer_formats()) && :json3 in S.get_public_serializer_formats()
            @test_throws S.SerializerDoesNotExist serialize(:xml, DseCategory[])
            @test_throws S.SerializerDoesNotExist S.unregister_serializer("nonsense")    # test_unregister_unknown_serializer
        finally
            delete!(S.REGISTERED_SERIALIZERS, :json3); delete!(S.UNREGISTERED_SERIALIZERS, :xml)
        end
        all_, pub = Set(serializer_formats()), Set(S.get_public_serializer_formats())   # test_builtin_serializers
        @test :xml in all_ && :xml in pub && :json2 in all_ && :json2 in pub
        @test :python in all_ && !(:python in pub)
        e = try S.get_serializer("nonsense") catch e; e end                              # test_get_unknown_serializer
        @test e isa S.SerializerDoesNotExist && occursin("nonsense", sprint(showerror, e))
        @test_throws S.SerializerDoesNotExist S.get_deserializer("nonsense")             # test_get_unknown_deserializer
        port_block() do
            c = save!(DseCategory(name = "Sports"))
            s = S.get_serializer(:json2)([c])                                            # (a module of SERIALIZATION_MODULES)
            @test s == serialize(:json, [c])
            @test only(S.get_deserializer("json2")(s)).object.name == "Sports"
            ds = serialize(:python, [c])                                                 # (the python format: the dictionaries)
            @test ds[1]["fields"]["name"] == "Sports" && only(deserialize(:python, ds)).object.name == "Sports"
        end
    end
    # a format of your own, by module: serialize, deserialize, dumpdata and a fixture file
    override_settings(SERIALIZATION_MODULES = Dict("csv" => DseCsvSerializer)) do
        port_block() do
            c = save!(DseCategory(name = "Sports"))
            s = serialize(:csv, [c])
            @test s == "$(dse_label(DseCategory)),$(c.id),Sports\n"
            @test dumpdata(dse_label(DseCategory); format = :csv) == s
            dir = mktempdir()
            write(joinpath(dir, "cats.csv"), "$(dse_label(DseCategory)),$(c.id + 100),Music\n")
            override_settings(FIXTURE_DIRS = [dir]) do
                redirect_stdout(devnull) do
                    loaddata("cats")
                end
            end
            @test get(DseCategory; id = c.id + 100).name == "Music"
            @test Juango.fixture_format("x.csv") === :csv
        end
    end
    # a module overriding a built-in format; a dotted name; a serialization-only module
    override_settings(SERIALIZATION_MODULES = Dict("yaml" => (serialize = (objs; kw...) -> "custom yaml",), "csv" => join(string.(fullname(DseCsvSerializer)), "."))) do
        @test serialize(:yaml, DseCategory[]) == "custom yaml"
        @test_throws ArgumentError deserialize(:yaml, "x")
        @test serialize(:csv, DseCategory[]) == ""
    end
    @test !(:csv in serializer_formats())
end

# (a serializer module of the tests': "csv", one "label,pk,name" line per object, for models with a name)
module DseCsvSerializer
using Juango
serialize(objs; kw...) = join(("$(Juango.serial_label(typeof(o))),$(o.pk),$(o.name)\n" for o in objs))
function deserialize(data; kw...)
    [Dict{String,Any}("model" => m, "pk" => parse(Int, pk), "fields" => Dict{String,Any}("name" => n))
     for (m, pk, n) in (split(l, ',') for l in split(data, '\n') if !isempty(l))]
end
end

@testset "django serializers: SerializerRegistrationTests, SERIALIZATION_MODULES (#518)" begin
    S = Juango
    override_settings(SERIALIZATION_MODULES = Dict("json2" => (serialize = (objs; kw...) -> serialize(:json, objs; kw...),
                                                                deserialize = (data; kw...) -> deserialize(:json, data)))) do
        try
            S.register_serializer("json3", (serialize = (objs; kw...) -> serialize(:json, objs; kw...),))   # test_register
            pub = S.get_public_serializer_formats()
            @test :json3 in pub && :json2 in pub && :xml in pub
            S.unregister_serializer("xml")                                               # test_unregister
            @test !(:xml in S.get_public_serializer_formats()) && :json3 in S.get_public_serializer_formats()
            @test_throws S.SerializerDoesNotExist serialize(:xml, DseCategory[])
            @test_throws S.SerializerDoesNotExist S.unregister_serializer("nonsense")    # test_unregister_unknown_serializer
        finally
            delete!(S.REGISTERED_SERIALIZERS, :json3); delete!(S.UNREGISTERED_SERIALIZERS, :xml)
        end
        all_, pub = Set(serializer_formats()), Set(S.get_public_serializer_formats())   # test_builtin_serializers
        @test :xml in all_ && :xml in pub && :json2 in all_ && :json2 in pub
        @test :python in all_ && !(:python in pub)
        e = try S.get_serializer("nonsense") catch e; e end                              # test_get_unknown_serializer
        @test e isa S.SerializerDoesNotExist && occursin("nonsense", sprint(showerror, e))
        @test_throws S.SerializerDoesNotExist S.get_deserializer("nonsense")             # test_get_unknown_deserializer
        port_block() do
            c = save!(DseCategory(name = "Sports"))
            s = S.get_serializer(:json2)([c])                                            # (a module of SERIALIZATION_MODULES)
            @test s == serialize(:json, [c])
            @test only(S.get_deserializer("json2")(s)).object.name == "Sports"
            ds = serialize(:python, [c])                                                 # (the python format: the dictionaries)
            @test ds[1]["fields"]["name"] == "Sports" && only(deserialize(:python, ds)).object.name == "Sports"
        end
    end
    # a format of your own, by module: serialize, deserialize, dumpdata and a fixture file
    override_settings(SERIALIZATION_MODULES = Dict("csv" => DseCsvSerializer)) do
        port_block() do
            c = save!(DseCategory(name = "Sports"))
            s = serialize(:csv, [c])
            @test s == "$(dse_label(DseCategory)),$(c.id),Sports\n"
            @test dumpdata(dse_label(DseCategory); format = :csv) == s
            dir = mktempdir()
            write(joinpath(dir, "cats.csv"), "$(dse_label(DseCategory)),$(c.id + 100),Music\n")
            override_settings(FIXTURE_DIRS = [dir]) do
                redirect_stdout(devnull) do
                    loaddata("cats")
                end
            end
            @test get(DseCategory; id = c.id + 100).name == "Music"
            @test Juango.fixture_format("x.csv") === :csv
        end
    end
    # a module overriding a built-in format; a dotted name; a serialization-only module
    override_settings(SERIALIZATION_MODULES = Dict("yaml" => (serialize = (objs; kw...) -> "custom yaml",), "csv" => join(string.(fullname(DseCsvSerializer)), "."))) do
        @test serialize(:yaml, DseCategory[]) == "custom yaml"
        @test_throws ArgumentError deserialize(:yaml, "x")
        @test serialize(:csv, DseCategory[]) == ""
    end
    @test !(:csv in serializer_formats())
end
