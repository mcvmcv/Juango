# Django's field_subclassing tests, ported (#227): TestDbType, DescriptorClassTest (#593). A Django Field subclass
# overriding `db_type` is a field with `db_type = "..."` (or a Dict of vendor => type) in Juango; one with a
# descriptor_class is a field with `descriptor_class = D`, D <: Juango.FieldDescriptor.
# julia --project=test test/django_field_subclassing.jl   (see setup.jl)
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

# --- DescriptorClassTest (#593): a field's descriptor_class. CustomDeferredAttribute counts its calls on the object
# (Django's setattr(instance, "_name_get_count", n): Juango's instance_cache) ---------------------------------------
struct DfsCountingAttribute <: Juango.FieldDescriptor
    field::Juango.Field
end
function dfs_count_call!(obj, d, which)
    c = instance_cache(obj)
    k = Symbol("_", Juango.attname(d.field), "_", which, "_count")
    c[k] = get(c, k, 0) + 1
end
function Juango.descriptor_get(d::DfsCountingAttribute, obj)
    dfs_count_call!(obj, d, "get")
    Juango.instance_value(obj, d.field)
end
function Juango.descriptor_set!(d::DfsCountingAttribute, obj, v)
    dfs_count_call!(obj, d, "set")
    Juango.set_instance_value!(obj, d.field, v)
end
DfsCustomDescriptorField(; kw...) = CharField(; descriptor_class = DfsCountingAttribute, kw...)
# a descriptor that changes the value both ways (only its get given: the default set)
struct DfsShout <: Juango.FieldDescriptor
    field::Juango.Field
end
Juango.descriptor_get(d::DfsShout, obj) = (v = Juango.instance_value(obj, d.field); v === nothing ? v : uppercase(v))
@model struct DfsCustomDescriptorModel
    name = DfsCustomDescriptorField(max_length = 32)
    shout = CharField(max_length = 32, default = "", descriptor_class = DfsShout)
    plain = CharField(max_length = 32, default = "")
    Meta(table = "dfs_customdescriptor")
end
@model struct DfsDescriptorRef                       # a foreign key's descriptor_class: on owner_id
    owner = ForeignKey(DfsCustomDescriptorModel; on_delete = :CASCADE, null = true, descriptor_class = DfsCountingAttribute)
    Meta(table = "dfs_descriptorref")
end
@model struct DfsDescriptorChild <: DfsCustomDescriptorModel     # a multi-table child: its parent's descriptors
    extra = CharField(max_length = 10, default = "")
    Meta(table = "dfs_descriptorchild")
end
@model struct DfsDescriptorKeyed                     # a primary key field with a descriptor: obj.pk goes through it
    code = DfsCustomDescriptorField(max_length = 10, primary_key = true)
    Meta(table = "dfs_descriptorkeyed")
end
@model struct DfsShoutKeyed                          # a key field whose descriptor changes the value (#603)
    code = CharField(max_length = 10, primary_key = true, descriptor_class = DfsShout)
    label = CharField(max_length = 10, default = "")
    Meta(table = "dfs_shoutkeyed")
end
@model struct DfsShoutPair                           # a composite key, one part with a descriptor (#603)
    tenant = IntegerField()
    code = CharField(max_length = 10, descriptor_class = DfsShout)
    label = CharField(max_length = 10, default = "")
    Meta(table = "dfs_shoutpair", pk = CompositePrimaryKey(:tenant, :code))
end
redirect_stdout(devnull) do
    ms = [DfsCustomDescriptorModel, DfsDescriptorRef, DfsDescriptorChild, DfsDescriptorKeyed, DfsShoutKeyed, DfsShoutPair]
    Juango.sync_models!(ms); append!(PORT_MODELS, ms)
end

@testset "django field_subclassing: DescriptorClassTest (#593)" begin
    # test_descriptor_class
    m = DfsCustomDescriptorModel()
    @test !hasproperty(m, :_name_get_count)
    # The field is set to its default in the model constructor.
    @test m._name_set_count == 1
    m.name = "foo"
    @test !hasproperty(m, :_name_get_count)
    @test m._name_set_count == 2
    @test m.name == "foo"
    @test m._name_get_count == 1
    @test m._name_set_count == 2
    m.name = "bar"
    @test m._name_get_count == 1
    @test m._name_set_count == 3
    @test m.name == "bar"
    @test m._name_get_count == 2
    @test m._name_set_count == 3

    # (Juango's) the descriptors on each model, Django's Model.name; other fields' are DeferredAttributes
    d = Juango.field_descriptor(DfsCustomDescriptorModel, :name)
    @test d isa DfsCountingAttribute && d.field === Juango.getfield_meta(DfsCustomDescriptorModel, :name)
    @test Juango.field_descriptor(DfsCustomDescriptorModel, :plain) isa Juango.DeferredAttribute
    @test Juango.field_descriptor(DfsDescriptorRef, :owner_id) isa DfsCountingAttribute
    @test Juango.field_descriptor(DfsDescriptorChild, :name) isa DfsCountingAttribute
    # a constructor's keyword goes through the set once; the get changes what's read, not what's stored
    s = DfsCustomDescriptorModel(name = "x", shout = "hey")
    @test s._name_set_count == 1 && s.shout == "HEY" && s.plain == ""
    @test Juango.instance_value(s, Juango.getfield_meta(DfsCustomDescriptorModel, :shout)) == "hey"
    @test render(Template("{{ o.shout }} {{ o.plain }}"), Dict{String,Any}("o" => s)) == "HEY "
    @test value_from_object(Juango.getfield_meta(DfsCustomDescriptorModel, :shout), s) == "HEY"
    # a model without descriptor fields is untouched
    @test Juango.model_descriptors(DfsTyped).plain && isempty(Juango.model_descriptors(DfsTyped).descs)
    @test !Juango.model_descriptors(DfsCustomDescriptorModel).plain
    port_block() do
        save!(s)
        # (saved through the get, as Django's Field.pre_save, getattr, #595; the object keeps its own value)
        @test only(values(objects(DfsCustomDescriptorModel), "shout"))[:shout] == "HEY"
        @test Juango.instance_value(s, Juango.getfield_meta(DfsCustomDescriptorModel, :shout)) == "hey"
        # a row read from the database: each value through the set, as Django's __init__
        r = get(DfsCustomDescriptorModel; pk = s.pk)
        @test r._name_set_count == 1 && !hasproperty(r, :_name_get_count)
        @test r.name == "x" && r._name_get_count == 1 && r.shout == "HEY"
        # a deferred field: loaded, then through the get
        r = get(defer(objects(DfsCustomDescriptorModel), :name, :shout); pk = s.pk)
        @test r.shout == "HEY" && r.name == "x" && r._name_get_count == 1
        # a foreign key's descriptor is on owner_id: the related object assigned sets it too
        ref = DfsDescriptorRef()
        @test ref._owner_id_set_count == 1
        ref.owner = s
        @test ref._owner_id_set_count == 2 && ref.owner_id == s.pk && ref._owner_id_get_count == 1
        @test ref.owner == s
        save!(ref)
        @test get(DfsDescriptorRef; owner = s).owner_id == s.pk
        # an inherited field's descriptor, on the child
        c = create(DfsDescriptorChild; name = "kid", shout = "low")
        @test c.shout == "LOW" && c._name_set_count == 1
        c2 = get(DfsDescriptorChild; pk = c.pk)
        @test c2.shout == "LOW" && c2.name == "kid" && c2._name_get_count == 1
    end
end

# Django's other uses of a field's descriptor (#595): refresh_from_db and deferred loading set through it
# (setattr(self, attname, getattr(db_instance, attname))), Field.pre_save reads through it (getattr), and so do
# Model.pk's get and set (getattr/setattr on the key field's attname)
@testset "django field_subclassing: descriptors in refresh, deferred loading, pre_save, pk (#595)" begin
    shout = Juango.getfield_meta(DfsCustomDescriptorModel, :shout)
    port_block() do
        # save: pre_save reads each field through its descriptor, once
        m = DfsCustomDescriptorModel(name = "foo", shout = "quiet")
        @test m._name_set_count == 1 && !hasproperty(m, :_name_get_count)
        save!(m)
        @test m._name_get_count == 1 && m._name_set_count == 1
        @test only(values(filter(objects(DfsCustomDescriptorModel); pk = m.pk), "shout"))[:shout] == "QUIET"
        @test Juango.instance_value(m, shout) == "quiet"          # (what's saved isn't stored back)
        save!(m; update_fields = [:plain])                        # (only the fields saved)
        @test m._name_get_count == 1
        save!(m; update_fields = [:name])
        @test m._name_get_count == 2 && m._name_set_count == 1
        # refresh: each reloaded field set through its descriptor (the reloaded copy's get, then this object's set)
        update!(filter(objects(DfsCustomDescriptorModel); pk = m.pk); name = "bar", shout = "low")
        refresh!(m)
        @test m._name_set_count == 2 && m._name_get_count == 2   # (the counts are this object's: they stay)
        @test Juango.instance_value(m, shout) == "LOW"            # (the copy's get, stored by the set)
        @test m.name == "bar" && m._name_get_count == 3
        refresh!(m; fields = [:name])
        @test m._name_set_count == 3 && m._name_get_count == 3
        refresh!(m; fields = [:plain])                            # (a field without one: the name isn't set)
        @test m._name_set_count == 3
        refresh!(m; fields = [:name], from_queryset = objects(DfsCustomDescriptorModel))
        @test m._name_set_count == 4
        # a deferred field: not set when the row is read (Django's __init__ skips it), then its get loads it,
        # and loading sets it
        d = get(defer(objects(DfsCustomDescriptorModel), :name); pk = m.pk)
        @test !hasproperty(d, :_name_set_count) && !hasproperty(d, :_name_get_count)
        @test d.name == "bar"
        @test d._name_get_count == 1 && d._name_set_count == 1
        @test d.name == "bar" && d._name_get_count == 2 && d._name_set_count == 1
        d = get(only(objects(DfsCustomDescriptorModel), :plain); pk = m.pk)     # (loaded with another field)
        @test d.shout == "LOW" && d._name_set_count == 1 && !hasproperty(d, :_name_get_count)
        # deferred loading for peers (FETCH_PEERS): each peer's value set through the descriptor
        save!(DfsCustomDescriptorModel(name = "baz"))
        ds = collect(order_by(defer(fetch_mode(objects(DfsCustomDescriptorModel), FETCH_PEERS), :name), :id))
        @test length(ds) == 2 && !hasproperty(ds[2], :_name_set_count)
        @test ds[1].name == "bar"
        @test ds[2]._name_set_count == 1 && !hasproperty(ds[2], :_name_get_count) && ds[2].name == "baz"
        # obj.pk = v sets the key field through its descriptor, and obj.pk reads it through it
        k = DfsDescriptorKeyed()
        @test k._code_set_count == 1
        k.pk = "k1"
        @test k._code_set_count == 2 && !hasproperty(k, :_code_get_count)
        @test k.pk == "k1" && k._code_get_count == 1
        save!(k)
        k2 = get(DfsDescriptorKeyed; pk = "k1")
        @test k2._code_set_count == 1 && k2.pk == "k1" && k2._code_get_count == 1
    end
end

# Django's bulk_create and bulk_update read each value through the field's descriptor (pre_save's getattr, and
# bulk_update's getattr(obj, field.attname)), and the primary key through _get_pk_val (getattr), as save! does (#603)
@testset "django field_subclassing: descriptors in bulk_create, bulk_update and save!'s key (#603)" begin
    shout = Juango.getfield_meta(DfsCustomDescriptorModel, :shout)
    code = Juango.getfield_meta(DfsShoutKeyed, :code)
    pcode = Juango.getfield_meta(DfsShoutPair, :code)
    port_block() do
        # bulk_create: each value through its descriptor, once; the objects keep their own values
        ms = [DfsCustomDescriptorModel(name = "b$i", shout = "one$i") for i in 1:3]
        bulk_create(ms)
        @test all(m -> m._name_get_count == 1 && m._name_set_count == 1, ms)
        @test sort([r[:shout] for r in values(objects(DfsCustomDescriptorModel), "shout")]) == ["ONE1", "ONE2", "ONE3"]
        @test Juango.instance_value(ms[1], shout) == "one1"
        @test all(m -> m.pk !== nothing, ms)
        # bulk_update: the fields named, each through its descriptor once
        foreach(m -> (m.shout = "two"), ms)
        @test bulk_update(ms, [:shout]) == 3
        @test all(m -> m._name_get_count == 1, ms)
        @test unique([r[:shout] for r in values(objects(DfsCustomDescriptorModel), "shout")]) == ["TWO"]
        @test Juango.instance_value(ms[2], shout) == "two"
        bulk_update(ms, [:name])
        @test all(m -> m._name_get_count == 2, ms)

        # save!: a natural key written through its descriptor (_get_pk_val), as the other fields; the object keeps its own
        s = DfsShoutKeyed(code = "k1", label = "a")
        save!(s)
        @test [r[:code] for r in values(objects(DfsShoutKeyed), "code")] == ["K1"]
        @test Juango.instance_value(s, code) == "k1" && s.pk == "K1"
        s.label = "b"; save!(s)                                  # (an UPDATE of that row: WHERE code = 'K1')
        @test count(objects(DfsShoutKeyed)) == 1 && get(DfsShoutKeyed; pk = "K1").label == "b"
        save!(s; update_fields = [:label])
        @test count(objects(DfsShoutKeyed)) == 1
        # bulk_create: the key through its descriptor too
        bulk_create([DfsShoutKeyed(code = "k2", label = "c")])
        @test get(DfsShoutKeyed; pk = "K2").label == "c"
        # bulk_update: the row the key's descriptor gives
        @test bulk_update([DfsShoutKeyed(code = "k2", label = "d")], [:label]) == 1
        @test get(DfsShoutKeyed; pk = "K2").label == "d"

        # a composite key: each part through its descriptor
        p = DfsShoutPair(tenant = 1, code = "x", label = "a")
        save!(p)
        @test only(values(objects(DfsShoutPair), "code"))[:code] == "X"
        @test Juango.instance_value(p, pcode) == "x"
        p.label = "b"; save!(p)
        @test count(objects(DfsShoutPair)) == 1 && get(DfsShoutPair; tenant = 1, code = "X").label == "b"
        bulk_create([DfsShoutPair(tenant = 2, code = "y", label = "c")])
        @test get(DfsShoutPair; tenant = 2, code = "Y").label == "c"
        @test bulk_update([DfsShoutPair(tenant = 2, code = "y", label = "e")], [:label]) == 1
        @test get(DfsShoutPair; tenant = 2, code = "Y").label == "e"
    end
end
