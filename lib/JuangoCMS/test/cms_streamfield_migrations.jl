# StreamField data migrations (#550), with Wagtail's tests ported (wagtail/tests/streamfield_migrations/: test_simple_structures,
# test_nested_structures, test_old_list, test_bad_data, test_migrations, test_migration_names), on the models of
# wagtail.test.streamfield_migrations (a plain model and a page type with the same StreamField).
# julia --project=test lib/JuangoCMS/test/cms_streamfield_migrations.jl   (from Juango's root; see test/setup.jl)
@isdefined(CMS_SETUP_DONE) || include(joinpath(@__DIR__, "cms_setup.jl"))

module CmsStreamfieldMigrationsTests
using Juango, JuangoCMS
sfm_simple_struct() = StructBlock([:char1 => CharBlock(), :char2 => CharBlock()])
sfm_simple_stream() = StreamBlock([:char1 => CharBlock(), :char2 => CharBlock()])
sfm_nested(T) = T([:char1 => CharBlock(), :stream1 => sfm_simple_stream(), :struct1 => sfm_simple_struct(), :list1 => ListBlock(CharBlock())])
"Wagtail's BaseStreamBlock of the streamfield_migrations test app."
sfm_base_stream() = [:char1 => CharBlock(), :char2 => CharBlock(), :simplestruct => sfm_simple_struct(), :simplestream => sfm_simple_stream(),
                     :simplelist => ListBlock(CharBlock()), :nestedstruct => sfm_nested(StructBlock), :nestedstream => sfm_nested(StreamBlock),
                     :nestedlist_struct => ListBlock(sfm_simple_struct()), :nestedlist_stream => ListBlock(sfm_simple_stream())]
@model struct SfmSampleModel
    content = StreamField(sfm_base_stream(); blank = true)
    Meta(app_label = "cmstests", table = "cmstests_sfmsamplemodel")
end
@model struct SfmSamplePage <: Page
    content = StreamField(sfm_base_stream(); blank = true)
    Meta(app_label = "cmstests", table = "cmstests_sfmsamplepage")
end
end # module CmsStreamfieldMigrationsTests
const SFM = CmsStreamfieldMigrationsTests

redirect_stdout(devnull) do
    ms = Any[SFM.SfmSampleModel, SFM.SfmSamplePage]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms); append!(CMS_EXTRA_TYPES, Any[SFM.SfmSamplePage])
end

const SFM_IDS = Ref(0)
"A stored stream child (a Dict of type, value and id)."
sfm_b(t, v) = Dict{String,Any}("type" => t, "value" => v, "id" => "sfm-" * string(SFM_IDS[] += 1))
sfm_struct(c1 = "Char Block 1", c2 = "Char Block 2") = Dict{String,Any}("char1" => c1, "char2" => c2)
sfm_item(v) = Dict{String,Any}("type" => "item", "value" => v, "id" => "sfm-" * string(SFM_IDS[] += 1))
const SFM_FIELD = (SFM.SfmSampleModel, :content)
sfm_apply(raw, path, op) = apply_changes_to_raw_data(raw, path, op; streamfield = SFM_FIELD)

"A field's stored JSON, read with SQL."
function sfm_raw(T, id)
    v = only(Juango.execute("SELECT content FROM $(Juango.quote_name(Juango.backend(), Juango.modelmeta(T).table)) WHERE id = ?", Any[id]))[:content]
    v isa AbstractString ? Juango.JSON.parse(v) : v
end
"Run a MigrateStreamData on the database as `migrate` runs it (from the models' state now)."
function sfm_migrate(T; operations_and_block_paths = [(RenameStreamChildrenOperation("char1", "renamed1"), "")], revisions_from = nothing, kw...)
    op = MigrateStreamData("cmstests", Juango.modelmeta(T).name, "content", operations_and_block_paths; revisions_from, kw...)
    st = Juango.models_state()
    acts = Juango.Migrations.op_actions(op, Juango.backend(), st, Juango.copy_state(st), String[]; app = "cmstests")
    Juango.atomic(() -> foreach(Juango.Migrations.run_action, acts))
end
sfm_page(content; slug = "sfm-" * string(SFM_IDS[] += 1)) =
    add_child!(get(objects(Page); id = 1), SFM.SfmSamplePage(; title = slug, slug, content))
"Three instances as Wagtail's BaseMigrationTest._get_test_instances."
sfm_instances() = [[sfm_b("char1", "Test char 1"), sfm_b("char1", "Test char 2"), sfm_b("char2", "Test char 3"), sfm_b("char2", "Test char 4")],
                   [sfm_b("char1", "Test char 1"), sfm_b("char1", "Test char 2"), sfm_b("char2", "Test char 3")],
                   [sfm_b("char2", "Test char 1"), sfm_b("char2", "Test char 2"), sfm_b("char2", "Test char 3")]]
"Wagtail's assertBlocksRenamed."
function sfm_renamed(old, new; altered = true)
    length(old) == length(new) || return false
    all(zip(old, new)) do (o, n)
        o["id"] == n["id"] && (altered && o["type"] == "char1" ? n["type"] == "renamed1" : n["type"] == o["type"])
    end
end
rev_stream(rev) = (c = rev.content["content"]; c isa AbstractString ? Juango.JSON.parse(c) : c)

@testset "cms streamfield_migrations test_simple_structures: FieldChildBlockTest" begin
    raw = [sfm_b("char1", "Char Block 1"), sfm_b("char2", "Char Block 2"), sfm_b("char1", "Char Block 1"), sfm_b("char2", "Char Block 2")]
    a = sfm_apply(raw, "", RenameStreamChildrenOperation(old_name = "char1", new_name = "renamed1"))       # test_rename
    @test a[1]["type"] == "renamed1" && a[3]["type"] == "renamed1"
    @test a[1]["id"] == raw[1]["id"] && a[3]["id"] == raw[3]["id"] && a[1]["value"] == raw[1]["value"]
    @test a[2] == raw[2] && a[4] == raw[4]
    @test raw[1]["type"] == "char1"                                     # (the data given isn't changed)
    a = sfm_apply(raw, "", RemoveStreamChildrenOperation(name = "char1"))                                     # test_remove
    @test a == [raw[2], raw[4]]
    a = sfm_apply(raw, "", StreamChildrenToListBlockOperation(block_name = "char1", list_block_name = "list1"))   # test_combine_to_listblock
    @test length(a) == 3 && a[1] == raw[2] && a[2] == raw[4]
    @test a[3]["type"] == "list1" && [x["type"] for x in a[3]["value"]] == ["item", "item"]
    @test [x["id"] for x in a[3]["value"]] == [raw[1]["id"], raw[3]["id"]] && [x["value"] for x in a[3]["value"]] == [raw[1]["value"], raw[3]["value"]]
    @test sfm_apply(raw, "", StreamChildrenToListBlockOperation("simplestruct", "list1")) == raw             # test_combine_to_listblock_no_existing_children
    a = sfm_apply(raw, "", StreamChildrenToStreamBlockOperation(["char1"], "stream1"))                         # test_combine_single_type_to_streamblock
    @test length(a) == 3 && a[1] == raw[2] && a[2] == raw[4] && a[3]["type"] == "stream1" && a[3]["value"] == [raw[1], raw[3]]
    a = sfm_apply(raw, "", StreamChildrenToStreamBlockOperation(block_names = ["char1", "char2"], stream_block_name = "stream1"))
    @test length(a) == 1 && a[1]["type"] == "stream1" && a[1]["value"] == raw                                 # test_combine_multiple_types_to_streamblock
    @test sfm_apply(raw, "", StreamChildrenToStreamBlockOperation(["simplestruct"], "stream1")) == raw       # test_combine_to_streamblock_no_existing_children
    a = sfm_apply(raw, "", StreamChildrenToStructBlockOperation("char1", "struct1"))                           # test_to_structblock
    @test a[1]["type"] == "struct1" && a[3]["type"] == "struct1" && a[2] == raw[2] && a[4] == raw[4]
    @test a[1]["value"]["char1"] == raw[1]["value"] && a[3]["value"]["char1"] == raw[3]["value"]
    a = sfm_apply(raw, "char1", AlterBlockValueOperation(new_value = "foo"))                                  # test_alter_value
    @test [x["value"] for x in a] == ["foo", raw[2]["value"], "foo", raw[4]["value"]]
end

@testset "cms streamfield_migrations test_simple_structures: FieldStructChildBlockTest, FieldStreamChildBlockTest, FieldListChildBlockTest" begin
    raw = [sfm_b("char1", "Char Block 1"), sfm_b("simplestruct", sfm_struct()), sfm_b("simplestruct", sfm_struct()), sfm_b("char2", "Char Block 2")]
    a = sfm_apply(raw, "simplestruct", RenameStructChildrenOperation("char1", "renamed1"))
    @test a[1] == raw[1] && a[4] == raw[4] && a[2]["id"] == raw[2]["id"] && a[2]["type"] == raw[2]["type"]   # test_blocks_and_data_not_operated_on_intact
    @test all(i -> length(a[i]["value"]) == 2 && !haskey(a[i]["value"], "char1") && a[i]["value"]["renamed1"] == raw[i]["value"]["char1"] &&
                   a[i]["value"]["char2"] == raw[i]["value"]["char2"], 2:3)                                       # test_rename
    a = sfm_apply(raw, "simplestruct", RemoveStructChildrenOperation("char1"))                                   # test_remove
    @test all(i -> collect(keys(a[i]["value"])) == ["char2"] && a[i]["value"]["char2"] == raw[i]["value"]["char2"], 2:3)

    raw = [sfm_b("char1", "Char Block 1"),
           sfm_b("simplestream", [sfm_b("char1", "Char Block 1"), sfm_b("char2", "Char Block 2"), sfm_b("char1", "Char Block 1")]),
           sfm_b("simplestream", [sfm_b("char1", "Char Block 1")]), sfm_b("char2", "Char Block 2")]
    a = sfm_apply(raw, "simplestream", RenameStreamChildrenOperation("char1", "renamed1"))
    @test a[1] == raw[1] && a[4] == raw[4] && a[2]["id"] == raw[2]["id"] && a[3]["type"] == "simplestream"
    @test [x["type"] for x in a[2]["value"]] == ["renamed1", "char2", "renamed1"] && a[3]["value"][1]["type"] == "renamed1"
    @test [x["id"] for x in a[2]["value"]] == [x["id"] for x in raw[2]["value"]] && a[2]["value"][2] == raw[2]["value"][2]
    a = sfm_apply(raw, "simplestream", RemoveStreamChildrenOperation("char1"))
    @test a[2]["value"] == [raw[2]["value"][2]] && isempty(a[3]["value"])

    raw = [sfm_b("char1", "Char Block 1"), sfm_b("simplelist", [sfm_item("Foo 1"), sfm_item("Foo 2")]), sfm_b("simplelist", [sfm_item("Foo 3")])]
    a = sfm_apply(raw, "simplelist", ListChildrenToStructBlockOperation(block_name = "text"))                   # test_to_structblock
    @test a[2]["value"][1]["value"] isa AbstractDict && a[2]["value"][1]["value"]["text"] == "Foo 1"
    @test a[2]["value"][2]["value"]["text"] == "Foo 2" && a[3]["value"][1]["value"]["text"] == "Foo 3"
end

@testset "cms streamfield_migrations test_nested_structures" begin
    nested = Dict{String,Any}("char1" => "Char Block 1", "struct1" => sfm_struct(), "list1" => [sfm_item("Foo")],
                              "stream1" => [sfm_b("char1", "Char Block 1"), sfm_b("char2", "Char Block 2"), sfm_b("char1", "Char Block 1")])
    raw = [sfm_b("char1", "Char Block 1"), sfm_b("nestedstruct", deepcopy(nested)), sfm_b("nestedstruct", deepcopy(nested))]
    a = sfm_apply(raw, "nestedstruct.stream1", RenameStreamChildrenOperation("char1", "renamed1"))   # FieldStructStreamChildBlockTest
    @test a[1] == raw[1] && all(i -> [x["type"] for x in a[i]["value"]["stream1"]] == ["renamed1", "char2", "renamed1"], 2:3)
    @test a[2]["value"]["struct1"] == raw[2]["value"]["struct1"] && a[2]["value"]["char1"] == "Char Block 1"
    a = sfm_apply(raw, "nestedstruct.stream1", RemoveStreamChildrenOperation("char1"))
    @test [x["type"] for x in a[2]["value"]["stream1"]] == ["char2"]
    a = sfm_apply(raw, "nestedstruct.struct1", RenameStructChildrenOperation("char1", "renamed1"))   # FieldStructStructChildBlockTest
    @test a[2]["value"]["struct1"] == Dict("renamed1" => "Char Block 1", "char2" => "Char Block 2")
    @test sfm_apply(raw, "nestedstruct.struct1", RemoveStructChildrenOperation("char1"))[3]["value"]["struct1"] == Dict("char2" => "Char Block 2")

    raw = [sfm_b("char1", "Char Block 1"),
           sfm_b("nestedstream", [sfm_b("char1", "x"), sfm_b("stream1", [sfm_b("char1", "a"), sfm_b("char2", "b")]),
                                  sfm_b("struct1", sfm_struct())])]
    a = sfm_apply(raw, "nestedstream.stream1", RenameStreamChildrenOperation("char1", "renamed1"))   # FieldStreamStreamChildBlockTest
    @test a[2]["value"][1] == raw[2]["value"][1] && [x["type"] for x in a[2]["value"][2]["value"]] == ["renamed1", "char2"]
    @test sfm_apply(raw, "nestedstream.stream1", RemoveStreamChildrenOperation("char1"))[2]["value"][2]["value"] == [raw[2]["value"][2]["value"][2]]
    a = sfm_apply(raw, "nestedstream.struct1", RenameStructChildrenOperation("char1", "renamed1"))   # FieldStreamStructChildBlockTest
    @test a[2]["value"][3]["value"] == Dict("renamed1" => "Char Block 1", "char2" => "Char Block 2") && a[2]["value"][3]["id"] == raw[2]["value"][3]["id"]
    @test sfm_apply(raw, "nestedstream.struct1", RemoveStructChildrenOperation("char1"))[2]["value"][3]["value"] == Dict("char2" => "Char Block 2")

    raw = [sfm_b("char1", "Char Block 1"),
           sfm_b("nestedlist_stream", [sfm_item([sfm_b("char1", "a"), sfm_b("char2", "b"), sfm_b("char1", "c")]), sfm_item([sfm_b("char1", "d")])]),
           sfm_b("nestedlist_struct", [sfm_item(sfm_struct()), sfm_item(sfm_struct())])]
    a = sfm_apply(raw, "nestedlist_stream.item", RenameStreamChildrenOperation("char1", "renamed1"))   # FieldListStreamChildBlockTest
    @test [x["type"] for x in a[2]["value"][1]["value"]] == ["renamed1", "char2", "renamed1"] && a[2]["value"][2]["value"][1]["type"] == "renamed1"
    @test [x["id"] for x in a[2]["value"]] == [x["id"] for x in raw[2]["value"]] && a[3] == raw[3]
    @test [x["type"] for x in sfm_apply(raw, "nestedlist_stream.item", RemoveStreamChildrenOperation("char1"))[2]["value"][1]["value"]] == ["char2"]
    a = sfm_apply(raw, "nestedlist_struct.item", RenameStructChildrenOperation("char1", "renamed1"))   # FieldListStructChildBlockTest
    @test all(x -> x["value"] == Dict("renamed1" => "Char Block 1", "char2" => "Char Block 2"), a[3]["value"]) && a[2] == raw[2]
    @test all(x -> x["value"] == Dict("char2" => "Char Block 2"), sfm_apply(raw, "nestedlist_struct.item", RemoveStructChildrenOperation("char1"))[3]["value"])
end

@testset "cms streamfield_migrations test_old_list" begin
    # OldListFormatNestedStreamTestCase: a ListBlock's items stored as plain values (before Wagtail 2.16)
    raw = Any[Dict{String,Any}("type" => "char1", "id" => "0001", "value" => "Char Block 1"),
              Dict{String,Any}("type" => "nestedlist_stream", "id" => "0002", "value" => Any[
                  Any[Dict{String,Any}("type" => "char1", "id" => "0003", "value" => "Char Block 1"),
                      Dict{String,Any}("type" => "char2", "id" => "0004", "value" => "Char Block 2"),
                      Dict{String,Any}("type" => "char1", "id" => "0005", "value" => "Char Block 1")],
                  Any[Dict{String,Any}("type" => "char1", "id" => "0006", "value" => "Char Block 1")]]),
              Dict{String,Any}("type" => "nestedlist_stream", "id" => "0007", "value" => Any[
                  Any[Dict{String,Any}("type" => "char1", "id" => "0008", "value" => "Char Block 1")]])]
    a = sfm_apply(raw, "nestedlist_stream.item", RenameStreamChildrenOperation("char1", "renamed1"))   # test_list_converted_to_new_format_in_recursion
    @test all(it -> it isa AbstractDict && it["type"] == "item" && haskey(it, "value"), vcat(a[2]["value"], a[3]["value"]))
    for (i, j, k) in [(2, 1, 1), (2, 1, 3), (2, 2, 1), (3, 1, 1)]
        @test a[i]["value"][j]["value"][k]["type"] == "renamed1"
        @test a[i]["value"][j]["value"][k]["id"] == raw[i]["value"][j][k]["id"]
        @test a[i]["value"][j]["value"][k]["value"] == raw[i]["value"][j][k]["value"]
    end
    @test a[2]["value"][1]["value"][2] == raw[2]["value"][1][2]
    a = sfm_apply(raw, "nestedlist_stream", ListChildrenToStructBlockOperation(block_name = "stream1"))   # test_list_converted_to_new_format_in_operation
    @test all(((n, it),) -> it["type"] == "item" && collect(keys(it["value"])) == ["stream1"] && it["value"]["stream1"] == raw[2]["value"][n],
              collect(enumerate(a[2]["value"])))
    # OldListFormatNestedStructTestCase
    raw = Any[Dict{String,Any}("type" => "nestedlist_struct", "id" => "0002", "value" => Any[sfm_struct(), sfm_struct()])]
    a = sfm_apply(raw, "nestedlist_struct.item", RenameStructChildrenOperation("char1", "renamed1"))
    @test all(it -> it["type"] == "item" && it["value"] == Dict("renamed1" => "Char Block 1", "char2" => "Char Block 2"), a[1]["value"])
    @test formatted_list_children(Any[]) == Any[]
end

@testset "cms streamfield_migrations test_bad_data: TestExceptionRaisedInRawData" begin
    raw = [sfm_b("char1", "Char Block 1"),
           sfm_b("nestedstruct", Dict{String,Any}("char1" => "x", "invalid_name2" => [Dict{String,Any}("type" => "char1", "value" => "foo", "id" => "0003")])),
           Dict{String,Any}("type" => "invalid_name1", "id" => "0001", "value" => sfm_struct("foo", "foo")),
           Dict{String,Any}("type" => "invalid_name1", "id" => "0002", "value" => sfm_struct("foo", "foo"))]
    e = try sfm_apply(raw, "invalid_name1", RenameStructChildrenOperation("char1", "renamed1")); nothing catch x; x end   # test_rename_invalid_stream_child
    @test e isa InvalidBlockDefError && occursin("No current block def named invalid_name1", sprint(showerror, e))
    e = try sfm_apply(raw, "nestedstruct.invalid_name2", RenameStreamChildrenOperation("char1", "renamed1")); nothing catch x; x end
    @test e isa InvalidBlockDefError && occursin("No current block def named invalid_name2", sprint(showerror, e))   # test_rename_invalid_struct_child
    @test_throws ArgumentError sfm_apply(raw, "char1.x", RenameStreamChildrenOperation("a", "b"))   # (a path through a field block)
end

@testset "cms streamfield_migrations test_migration_names" begin
    sfm_name(ops) = Juango.Migrations.suggest_name([MigrateStreamData("cmstests", "SfmSamplePage", "content", ops)], false)
    @test sfm_name([(RenameStreamChildrenOperation(old_name = "char1", new_name = "renamed1"), "")]) == "rename_char1_to_renamed1"   # test_rename
    @test sfm_name([(RemoveStreamChildrenOperation(name = "char1"), "")]) == "remove_char1"                                       # test_remove
    @test sfm_name([(RenameStreamChildrenOperation("char1", "renamed1"), ""), (RemoveStreamChildrenOperation("char1"), "simplestruct")]) ==
          "rename_char1_to_renamed1_remove_char1"                                                                                 # test_multiple
    op = MigrateStreamData(app_name = "cmstests", model_name = "SfmSamplePage", field_name = "content",
                           operations_and_block_paths = [(RemoveStreamChildrenOperation("char1"), "")])
    @test Juango.Migrations.formatted_description(op) == "p Migrate the StreamField data of cmstests.SfmSamplePage.content"
    @test isempty(Juango.Migrations.backwards(op, Juango.backend(), Juango.SchemaState(), Juango.SchemaState(), String[]))   # (unapplying does nothing)
end

@testset "cms streamfield_migrations test_migrations: TestNonPageModelWithoutRevisions" begin
    cms_block(; fixture = false) do
        objs = [create(SFM.SfmSampleModel; content = c) for c in sfm_instances()]
        before = Dict(o.id => sfm_raw(SFM.SfmSampleModel, o.id) for o in objs)
        sfm_migrate(SFM.SfmSampleModel)                                                         # test_migrate_stream_data
        @test all(o -> sfm_renamed(before[o.id], sfm_raw(SFM.SfmSampleModel, o.id)), objs)
        # (several operations in one migration; the error names the object and the block)
        sfm_migrate(SFM.SfmSampleModel; operations_and_block_paths = [(AlterBlockValueOperation("foo"), "char2"),
                                                                       (StreamChildrenToListBlockOperation("char2", "simplelist"), "")])
        raw = sfm_raw(SFM.SfmSampleModel, objs[1].id)
        @test [b["type"] for b in raw] == ["renamed1", "renamed1", "simplelist"] && [x["value"] for x in raw[3]["value"]] == ["foo", "foo"]
        @test [x for x in first_block_by_name(get(objects(SFM.SfmSampleModel); id = objs[1].id).content, "simplelist").value] == ["foo", "foo"]
        e = try sfm_migrate(SFM.SfmSampleModel; operations_and_block_paths = [(AlterBlockValueOperation("x"), "renamed1")]); nothing catch x; x end
        @test e isa InvalidBlockDefError &&
              sprint(showerror, e) == "InvalidBlockDefError: Invalid block def in SfmSampleModel object ($(objs[1].id))\nNo current block def named renamed1"
        delete!(objects(SFM.SfmSampleModel))
    end
end

"Wagtail's BaseMigrationTest.setUp with has_revisions: 5 revisions of each, 5 to 1 days ago, the second live."
function sfm_pages_with_revisions()
    pages = [sfm_page(c) for c in sfm_instances()]
    original, revisions = Dict{Int,Any}(), Dict{Int,Any}()
    for p in pages
        original[p.id] = sfm_raw(SFM.SfmSamplePage, p.id)
        for i in 0:4
            rev = save_revision!(p)
            update!(filter(objects(Revision); id = rev.id); created_at = Juango.timezone_now() - Day(5 - i))
            i == 1 && update!(filter(objects(Page); id = p.id); live_revision_id = rev.id)
        end
        revisions[p.id] = collect(order_by(filter(objects(Revision); object_id = string(p.id), base_content_type = get_for_model(Page)), "id"))
    end
    pages, original, revisions
end
sfm_live_latest(p) = (q = get(objects(Page); id = p.id); (q.live_revision_id, q.latest_revision_id))
sfm_new_revisions(p) = collect(order_by(filter(objects(Revision); object_id = string(p.id), base_content_type = get_for_model(Page)), "id"))

@testset "cms streamfield_migrations test_migrations: TestPage" begin
    cms_block() do
        pages, original, revisions = sfm_pages_with_revisions()
        sfm_migrate(SFM.SfmSamplePage)
        for p in pages
            @test sfm_renamed(original[p.id], sfm_raw(SFM.SfmSamplePage, p.id))                                    # test_migrate_stream_data
            @test all(((o, n),) -> sfm_renamed(rev_stream(o), rev_stream(n)), zip(revisions[p.id], sfm_new_revisions(p)))   # test_migrate_revisions
        end
    end
    cms_block() do                                                                    # test_always_migrate_live_and_latest_revisions
        pages, original, revisions = sfm_pages_with_revisions()
        sfm_migrate(SFM.SfmSamplePage; revisions_from = Juango.timezone_now() + Day(2))
        for p in pages
            ll = sfm_live_latest(p)
            @test all(((o, n),) -> sfm_renamed(rev_stream(o), rev_stream(n); altered = o.id in ll), zip(revisions[p.id], sfm_new_revisions(p)))
            @test count(o -> o.id in ll, revisions[p.id]) == 2
        end
    end
    cms_block() do                                                                    # test_migrate_revisions_from_date
        pages, original, revisions = sfm_pages_with_revisions()
        from = Juango.timezone_now() - Day(2) - Hour(1)
        sfm_migrate(SFM.SfmSamplePage; revisions_from = from)
        for p in pages
            ll = sfm_live_latest(p)
            altered = [o.id in ll || o.created_at > from for o in revisions[p.id]]
            @test altered == [false, true, false, true, true]
            @test all(((a, o, n),) -> sfm_renamed(rev_stream(o), rev_stream(n); altered = a), zip(altered, revisions[p.id], sfm_new_revisions(p)))
        end
        # (a Date is its midnight: revisions from tomorrow on are only the live and latest)
        sfm_migrate(SFM.SfmSamplePage; revisions_from = Date(Juango.timezone_now()) + Day(1),
                    operations_and_block_paths = [(RenameStreamChildrenOperation("char2", "renamed2"), "")])
        p = pages[1]
        @test [any(b -> b["type"] == "renamed2", rev_stream(n)) for n in sfm_new_revisions(p)] == [false, true, false, false, true]
    end
end

@testset "cms streamfield_migrations test_migrations: TestNullStreamField, StreamChildrenToListBlockOperationTestCase, TestRevisionHandling" begin
    cms_block() do                                                                    # TestNullStreamField
        p = sfm_page(Any[])
        save_revision!(p)
        Juango.execute_changes("UPDATE $(Juango.quote_name(Juango.backend(), "cmstests_sfmsamplepage")) SET content = 'null'")
        raw_text() = string(only(Juango.execute("SELECT content FROM cmstests_sfmsamplepage WHERE id = ?", Any[p.id]))[:content])
        @test raw_text() == "null"
        sfm_migrate(SFM.SfmSamplePage)
        @test raw_text() == "null"
    end
    cms_block() do                                                                    # test_state_not_shared_across_instances
        pages = [sfm_page([sfm_b("char1", "Char Block 1")]) for _ in 1:3]
        sfm_migrate(SFM.SfmSamplePage; operations_and_block_paths = [(StreamChildrenToListBlockOperation("char1", "list1"), "")])
        for p in pages
            b = sfm_raw(SFM.SfmSamplePage, p.id)[1]
            @test b["type"] == "list1" && length(b["value"]) == 1 && b["value"][1]["type"] == "item" && b["value"][1]["value"] == "Char Block 1"
        end
    end
    cms_block() do                                                                    # test_undefined_field_handled
        p = sfm_page([sfm_b("char1", "x")])
        rev = save_revision!(p)
        c = copy(rev.content); delete!(c, "content"); rev.content = c; save!(rev)
        sfm_migrate(SFM.SfmSamplePage)                                                  # (no error)
        @test !haskey(get(objects(Revision); id = rev.id).content, "content")
        @test sfm_raw(SFM.SfmSamplePage, p.id)[1]["type"] == "renamed1"
    end
end

const SFM_BAD_OPS = [(RenameStructChildrenOperation("char1", "renamed1"), "invalid_name1")]
sfm_invalid() = [Dict{String,Any}("type" => "invalid_name1", "id" => "0001", "value" => sfm_struct("foo", "foo")),
                 Dict{String,Any}("type" => "invalid_name1", "id" => "0002", "value" => sfm_struct("foo", "foo"))]
"Set a page's stored stream (with SQL: it may hold blocks the definition doesn't have)."
sfm_set_raw!(p, raw) = Juango.execute_changes("UPDATE cmstests_sfmsamplepage SET content = ? WHERE id = ?", Any[Juango.JSON.json(raw), p.id])
"A revision of the page whose stream has the invalid blocks, `days` days ago (BadDataMigrationTestCase.create_invalid_revision)."
function sfm_invalid_revision(p, days)
    rev = save_revision!(p)
    c = copy(rev.content); c["content"] = vcat(rev_stream(rev), sfm_invalid()); rev.content = c
    rev.created_at = Juango.timezone_now() - Day(days); save!(rev)
    get(objects(Revision); id = rev.id)
end
function sfm_revision!(p, days)
    rev = save_revision!(p)
    update!(filter(objects(Revision); id = rev.id); created_at = Juango.timezone_now() - Day(days))
end
sfm_bad_page() = sfm_page([sfm_b("char1", "Char Block 1"), sfm_b("nestedstruct", Dict{String,Any}("char1" => "x"))])
sfm_error(f) = try f(); nothing catch e; e end

@testset "cms streamfield_migrations test_bad_data: the instance, the latest, live and other revisions" begin
    cms_block() do                                                                    # TestExceptionRaisedForInstance
        p = sfm_bad_page()
        sfm_set_raw!(p, vcat(sfm_raw(SFM.SfmSamplePage, p.id), sfm_invalid()))
        e = sfm_error(() -> sfm_migrate(SFM.SfmSamplePage; operations_and_block_paths = SFM_BAD_OPS, revisions_from = Juango.timezone_now() + Day(2)))
        @test e isa InvalidBlockDefError && startswith(sprint(showerror, e), "InvalidBlockDefError: Invalid block def in SfmSamplePage object ($(p.id))")
    end
    cms_block() do                                                                    # TestExceptionRaisedForLatestRevision
        p = sfm_bad_page()
        foreach(i -> sfm_revision!(p, 5 - i), 0:3)
        bad = sfm_invalid_revision(p, 0)
        e = sfm_error(() -> sfm_migrate(SFM.SfmSamplePage; operations_and_block_paths = SFM_BAD_OPS))
        @test e isa InvalidBlockDefError &&
              startswith(sprint(showerror, e), "InvalidBlockDefError: Invalid block def in SfmSamplePage object ($(p.id)) for revision id ($(bad.id)) created at ")
    end
    cms_block() do                                                                    # TestExceptionRaisedForLiveRevision
        p = sfm_bad_page()
        bad = sfm_invalid_revision(p, 5)
        update!(filter(objects(Page); id = p.id); live_revision_id = bad.id)
        foreach(i -> sfm_revision!(p, 5 - i), 1:4)
        e = sfm_error(() -> sfm_migrate(SFM.SfmSamplePage; operations_and_block_paths = SFM_BAD_OPS))
        @test e isa InvalidBlockDefError && occursin("for revision id ($(bad.id))", sprint(showerror, e))
    end
    cms_block() do                                                                    # TestExceptionIgnoredForOtherRevisions
        p = sfm_bad_page()
        bad = sfm_invalid_revision(p, 5)
        foreach(i -> sfm_revision!(p, 5 - i), 1:4)
        mem = Juango.MemoryHandler()
        conf = Dict("handlers" => Dict("mem" => Dict("class" => mem, "level" => "ERROR")),
                    "loggers" => Dict("wagtail" => Dict("handlers" => ["mem"], "level" => "ERROR", "propagate" => false)))
        override_settings(LOGGING = conf) do
            sfm_migrate(SFM.SfmSamplePage; operations_and_block_paths = SFM_BAD_OPS)
        end
        @test length(mem.records) == 1
        r = mem.records[1]
        @test r.name == "wagtail.blocks.migrations.migrate_operation" && r.level == Juango.log_level(:error)
        lines = split(r.message, "\n")
        @test startswith(lines[1], "Invalid block def in SfmSamplePage object ($(p.id)) for revision id ($(bad.id)) created at ")
        @test lines[end] == "JuangoCMS.InvalidBlockDefError: No current block def named invalid_name1"
        @test any(b -> b["type"] == "invalid_name1", rev_stream(get(objects(Revision); id = bad.id)))   # (that revision left as it was)
    end
end

@testset "cms streamfield_migrations: in a migration file, and the definition given" begin
    cms_block(; fixture = false) do
        o = create(SFM.SfmSampleModel; content = [sfm_b("char1", "a")])
        dir = mktempdir()
        write(joinpath(dir, "0001_rename.jl"), """
            using Juango.Migrations, JuangoCMS
            Migration(operations = [MigrateStreamData("cmstests", "SfmSampleModel", "content",
                                                      [(RenameStreamChildrenOperation("char1", "char2"), "")])])
            """)
        m = Base.include(Module(), joinpath(dir, "0001_rename.jl"))
        @test m isa Juango.Migrations.Migration && only(m.operations) isa MigrateStreamData
        st = Juango.models_state()
        foreach(Juango.Migrations.run_action, Juango.Migrations.op_actions(only(m.operations), Juango.backend(), st, st, String[]))
        @test sfm_raw(SFM.SfmSampleModel, o.id)[1]["type"] == "char2"
        # (stream_block: the blocks as they were; a block named in the path that isn't in them is an error)
        old = StreamBlock([:char2 => CharBlock(), :gone => StructBlock([:a => CharBlock()])])
        Juango.execute_changes("UPDATE cmstests_sfmsamplemodel SET content = ? WHERE id = ?",
                               Any[Juango.JSON.json([sfm_b("gone", Dict("a" => "x"))]), o.id])
        sfm_migrate(SFM.SfmSampleModel; operations_and_block_paths = [(RenameStructChildrenOperation("a", "b"), "gone")], stream_block = old)
        @test sfm_raw(SFM.SfmSampleModel, o.id)[1]["value"] == Dict("b" => "x")
        @test sfm_error(() -> sfm_migrate(SFM.SfmSampleModel; operations_and_block_paths = [(RenameStructChildrenOperation("b", "c"), "gone")])) isa InvalidBlockDefError
        delete!(objects(SFM.SfmSampleModel))
    end
end
