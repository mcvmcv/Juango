# Django's field_subclassing tests, ported (#227): TestDbType. A Django Field subclass overriding `db_type` is a
# field with `db_type = "..."` (or a Dict of vendor => type) in Juango.
# julia --project=test test/django_field_subclassing.jl   (see setup.jl)
#
# Not translated: DescriptorClassTest (a field's descriptor_class; Juango's model instances are structs, whose
# fields are read and set directly).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@model struct DfsTyped
    name::String = TextField(db_type = "VARCHAR(20)")
    other::String = TextField(db_type = Dict("postgresql" => "VARCHAR(30)", "mysql" => "VARCHAR(30)", "sqlite" => "VARCHAR(30)"))
    plain::String = TextField(db_type = Dict("oracle" => "NCLOB"), default = "")
    Meta(table = "dfs_typed")
end
redirect_stdout(devnull) do
    Juango.sync_models!([DfsTyped]); push!(PORT_MODELS, DfsTyped)
end

@testset "django field_subclassing: TestDbType" begin
    b = Juango.backend()
    cols = Dict(string(n) => Juango.column_state(Juango.getfield_meta(DfsTyped, n)) for n in (:name, :other, :plain))
    # test_db_parameters_respects_db_type
    @test Juango.column_type_for(b, cols["name"]) == "VARCHAR(20)"
    @test Juango.column_type_for(b, cols["other"]) == "VARCHAR(30)"
    # a vendor the Dict doesn't name: the kind's own type
    @test Juango.column_type_for(b, cols["plain"]) == Juango.column_type_for(b, Juango.with_column(cols["plain"]; db_type = nothing))
    # the type is in the migration's column, and read back from it
    code = Juango.Migrations.column_code(cols["other"])
    @test occursin("db_type = Dict(", code) && Core.eval(Juango.Migrations, Meta.parse(code)) == cols["other"]
    @test Juango.Migrations.column_code(cols["name"]) == "Column(\"name\", :string; db_type = \"VARCHAR(20)\")"
    port_block() do
        create(DfsTyped; name = "abc", other = "def")
        @test only(collect(objects(DfsTyped))).name == "abc"
    end
end

# --- the Field API's hooks (#494): Django's custom fields in tests/custom_pk (MyWrapperField, MyAutoField),
# tests/serializers (TeamField), tests/model_forms (MarkupField), as Field(...; pre_save, to_python, ...) ---------
struct DfhWrapper
    value::String
end
Base.:(==)(a::DfhWrapper, b::DfhWrapper) = a.value == b.value
Base.hash(a::DfhWrapper, h::UInt) = hash(a.value, h)
Base.string(a::DfhWrapper) = a.value
const DFH_LETTERS = collect('a':'z')
# MyWrapperField: a CharField(max_length = 10) whose value is a DfhWrapper, made at save time when empty
dfh_wrap(v) = v === nothing || v == "" ? nothing : v isa DfhWrapper ? v : DfhWrapper(string(v))
function dfh_wrapper_pre_save(obj, add)
    v = obj.id
    (v === nothing || v == "") && (v = DfhWrapper(String(rand(DFH_LETTERS, 10))))
    v
end
DfhWrapperField(; kw...) = CharField(; max_length = 10, pre_save = dfh_wrapper_pre_save, to_python = dfh_wrap,
                                     from_db_value = dfh_wrap,
                                     get_db_prep_value = (v, vendor) -> v === nothing ? nothing : v isa DfhWrapper ? v.value : v, kw...)
@model struct DfhBar
    id = DfhWrapperField(primary_key = true)
    Meta(table = "dfh_bar")
end
@model struct DfhFoo
    bar = ForeignKey(DfhBar; on_delete = :CASCADE)
    Meta(table = "dfh_foo")
end
# MyAutoField: a BigAutoField whose values are DfhWrappers
@model struct DfhCustomAuto
    id = BigAutoField(primary_key = true, from_db_value = v -> v === nothing ? nothing : DfhWrapper(string(v)),
                      get_prep_value = v -> v isa DfhWrapper ? parse(Int, v.value) : v)
    Meta(table = "dfh_customauto")
end
# TeamField: a team stored as its title, serialized with value_to_string and read back with to_python
struct DfhTeam
    title::String
end
DfhTeamField() = CharField(max_length = 100, get_db_prep_save = (v, vendor) -> v isa DfhTeam ? v.title : v,
                           to_python = v -> v isa DfhTeam ? v : DfhTeam(string(v)),
                           from_db_value = v -> v === nothing ? nothing : DfhTeam(v),
                           value_to_string = obj -> "team:" * obj.team.title)
@model struct DfhPlayer
    name = CharField(max_length = 50)
    rank = IntegerField()
    team = DfhTeamField()
    Meta(table = "dfh_player")
end
# MarkupField: never on a form; a slug field with a form field of its own; a code checked by to_python
@model struct DfhMarkup
    name = CharField(max_length = 10)
    markup = CharField(max_length = 20, formfield = f -> nothing, default = "", blank = true)
    tag = CharField(max_length = 20, formfield = f -> SlugField(max_length = 5), verbose_name = "the tag")
    code = CharField(max_length = 5, default = "", to_python = v -> (v isa AbstractString && occursin(r"^[A-Z]*$", v)) ? v :
                     throw(ValidationError("Enter capitals.")))
    upper = CharField(max_length = 20, default = "", blank = true, pre_save = (o, add) -> uppercase(o.upper) * (add ? "+" : ""))
    Meta(table = "dfh_markup")
end
redirect_stdout(devnull) do
    ms = [DfhBar, DfhFoo, DfhCustomAuto, DfhPlayer, DfhMarkup]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django custom_pk: test_custom_field_pk, test_auto_field_subclass_create (#494)" begin
  port_block() do
    new_bar = create(DfhBar)
    @test new_bar.pk isa DfhWrapper && length(new_bar.pk.value) == 10        # (pre_save made it)
    new_foo = create(DfhFoo; bar = new_bar)
    f = get(DfhFoo; bar = new_bar.pk)
    @test f == new_foo && f.bar == new_bar && f.bar.pk isa DfhWrapper
    f = get(DfhFoo; bar = new_bar)
    @test f == new_foo && f.bar == new_bar
    @test get(DfhBar; pk = new_bar.pk).pk == new_bar.pk
    # test_auto_field_subclass_create / _bulk_create
    obj = create(DfhCustomAuto)
    @test obj.id isa DfhWrapper && get(DfhCustomAuto; pk = obj.id).id == obj.id
    o2 = DfhCustomAuto()
    bulk_create([o2])
    @test o2.id isa DfhWrapper
  end
end

@testset "django serializers: test_custom_field_serialization (#494)" begin
  port_block() do
    player = DfhPlayer(name = "Soslan Djanaev", rank = 1, team = DfhTeam("Spartak Moskva"))
    save!(player)
    @test get(DfhPlayer; pk = player.pk).team == DfhTeam("Spartak Moskva")
    s = serialize(:json, objects(DfhPlayer))
    @test JSON.parse(s)[1]["fields"]["team"] == "team:Spartak Moskva"
    d = only(deserialize(:json, s))
    @test d.object.team == DfhTeam("team:Spartak Moskva")          # (to_python of the text, as Django's)
  end
end

@testset "django model_forms: a model field's formfield; to_python and pre_save (#494)" begin
    # test_model_field_that_returns_none_to_exclude_itself_with_explicit_fields
    form = ModelForm(DfhMarkup; fields = [:name, :markup, :tag])
    @test [x.name for x in form.fields] == [:name, :tag]
    tag = form.fields[2]
    @test tag.kind === :slug && tag.max_length == 5 && tag.verbose_name == "The tag"
    @test !is_valid(ModelForm(DfhMarkup; data = Dict("name" => "x", "tag" => "a b"), fields = [:name, :tag]))
    @test is_valid(ModelForm(DfhMarkup; data = Dict("name" => "x", "tag" => "ab"), fields = [:name, :tag]))
    port_block() do
        # to_python in full_clean: the value it gives is kept, its ValidationError is the field's
        m = DfhMarkup(name = "n", tag = "t", code = "abc")
        err = try full_clean(m); nothing catch e; e end
        @test err isa ValidationError && err.errors[:code] == ["Enter capitals."]
        m.code = "AB"; full_clean(m); @test m.code == "AB"
        # pre_save: its value is saved and kept on the object; add says whether the row is new
        m.upper = "shout"; save!(m)
        @test m.upper == "SHOUT+" && get(DfhMarkup; pk = m.pk).upper == "SHOUT+"
        m.upper = "again"; save!(m)
        @test get(DfhMarkup; pk = m.pk).upper == "AGAIN"
        save!(m; update_fields = [:name]); @test get(DfhMarkup; pk = m.pk).upper == "AGAIN"   # (not a field being saved)
        bulk_create([DfhMarkup(name = "b", tag = "t", upper = "bulk")])
        @test get(DfhMarkup; name = "b").upper == "BULK+"
    end
end

# --- the rest of the Field API (#581): rel_db_type, get_internal_type, value_from_object; a foreign key to a custom key
# serialized as its text (Django's str(value) of a value that isn't a protected type) and read back through to_python ---
@model struct DfhCode
    code = CharField(max_length = 10, primary_key = true, db_type = "VARCHAR(12)", rel_db_type = Dict("sqlite" => "VARCHAR(14)",
                     "postgresql" => "VARCHAR(14)", "mysql" => "VARCHAR(14)"))
    Meta(table = "dfh_code")
end
@model struct DfhTyped
    tag = CharField(max_length = 10, unique = true, db_type = "VARCHAR(16)")
    Meta(table = "dfh_typed")
end
@model struct DfhCodeRef
    code = ForeignKey(DfhCode; on_delete = :CASCADE)
    typed = ForeignKey(DfhTyped; on_delete = :CASCADE, to_field = :tag, null = true)
    shout = CharField(max_length = 20, default = "", value_from_object = obj -> uppercase(obj.shout))
    Meta(table = "dfh_coderef")
end
@model struct DfhSmallAuto
    Meta(table = "dfh_smallauto", pk = SmallAutoField())
end
@model struct DfhIntAuto
    Meta(table = "dfh_intauto", pk = AutoField())
end
@model struct DfhAutoRefs
    small = ForeignKey(DfhSmallAuto; on_delete = :CASCADE)
    int = ForeignKey(DfhIntAuto; on_delete = :CASCADE)
    Meta(table = "dfh_autorefs")
end
redirect_stdout(devnull) do
    ms = [DfhCode, DfhTyped, DfhCodeRef, DfhSmallAuto, DfhIntAuto, DfhAutoRefs]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django field API: rel_db_type, get_internal_type, value_from_object (#581)" begin
    b = Juango.backend()
    ctype(M, n) = Juango.column_type_for(b, Juango.column_state(Juango.getfield_meta(M, n)))
    # rel_db_type: the column of a foreign key pointing at the field; without one, the field's db_type (Django's default)
    @test ctype(DfhCode, :code) == "VARCHAR(12)"
    @test ctype(DfhCodeRef, :code) == "VARCHAR(14)"
    @test ctype(DfhCodeRef, :typed) == "VARCHAR(16)"
    # model_fields test_rel_db_type: a key to an AutoField / SmallAutoField is that size of integer, not an identity
    @test ctype(DfhAutoRefs, :small) == Juango.column_type(b, :smallint, nothing)
    @test ctype(DfhAutoRefs, :int) == Juango.column_type(b, :int, nothing)
    # get_internal_type: Django's class names
    gt(M, n) = Juango.get_internal_type(Juango.getfield_meta(M, n))
    @test gt(DfhCodeRef, :code) == "ForeignKey" && gt(DfhCodeRef, :shout) == "CharField" && gt(DfhPlayer, :rank) == "IntegerField"
    @test Juango.get_internal_type(OneToOneField(DfhCode; on_delete = :CASCADE)) == "OneToOneField"
    @test Juango.get_internal_type(BigAutoField(primary_key = true)) == "BigAutoField"
    @test Juango.get_internal_type(DecimalField(max_digits = 5, decimal_places = 2)) == "DecimalField"
    port_block() do
        c = create(DfhCode; code = "abc")
        t = create(DfhTyped; tag = "t1")
        r = create(DfhCodeRef; code = c, typed = t, shout = "hello")
        @test get(DfhCodeRef; code = c).typed == t
        # value_from_object: the serializers' and model_to_dict's value
        f = Juango.getfield_meta(DfhCodeRef, :shout)
        @test value_from_object(f, r) == "HELLO" && model_to_dict(r)[:shout] == "HELLO"
        @test JSON.parse(serialize(:json, [r]))[1]["fields"]["shout"] == "HELLO"
        # a foreign key to a custom key field: its value as text, read back through the key field's to_python
        bar = create(DfhBar)
        foo = create(DfhFoo; bar = bar)
        s = serialize(:json, [foo])
        @test JSON.parse(s)[1]["fields"]["bar"] == bar.pk.value
        d = only(deserialize(:json, s))
        @test d.object.bar_id == bar.pk && d.object.bar_id isa DfhWrapper
    end
end
