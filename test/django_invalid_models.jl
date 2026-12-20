# Django's invalid_models_tests, ported (#227, part): the model checks of Meta names (models.E012, E013, E016),
# ordering (E015), columns (E007) and reverse accessor / query name clashes (fields.E302-E305).
# julia --project=test test/django_invalid_models.jl   (see setup.jl)
#
# `Juango.model_check_issues(T)` gives a model's problems; `manage.jl check` (tag models) runs it for every model.
# Juango refuses many of Django's other invalid definitions when the model is made (a DecimalField without
# max_digits, on_delete = :SET_NULL without null, ...), so those checks have nothing left to find.
# Each test keeps its Django name in a comment.
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

dim(T) = [(m.id, m.msg) for m in Juango.model_check_issues(T)]
const DIM = "project."

# --- Meta names (IndexTogetherTests, UniqueTogetherTests, IndexesTests, ConstraintsTests) ----------------------
@model struct DimUtMissing
    name = CharField(max_length = 10)
    Meta(table = "dim_ut_missing", unique_together = [(:name, :missing_field)])
end
@model struct DimUtM2M
    name = CharField(max_length = 10)
    m2m = ManyToManyField(DimUtMissing; related_name = :dim_ut_m2m)
    Meta(table = "dim_ut_m2m", unique_together = [(:name, :m2m)])
end
@model struct DimParent
    field1 = IntegerField()
    Meta(table = "dim_parent")
end
@model struct DimChild <: DimParent
    field2 = IntegerField()
    Meta(table = "dim_child", unique_together = [(:field1, :field2)])
end
@model struct DimIdx
    name = CharField(max_length = 10)
    Meta(table = "dim_idx", indexes = [Index(fields = [:missing_field], name = "dim_idx_missing")])
end
@model struct DimCons
    age = IntegerField()
    Meta(table = "dim_cons", constraints = [UniqueConstraint(fields = [:missing_field], name = "dim_cons_missing")])
end
@model struct DimOk
    name = CharField(max_length = 10)
    code = CharField(max_length = 10)
    Meta(table = "dim_ok", unique_together = [(:name, :code)], indexes = [Index(fields = [:name, "-code"], name = "dim_ok_idx")],
         constraints = [UniqueConstraint(fields = [:code], name = "dim_ok_code")], ordering = ["-name", "code", "pk", "?"])
end
# --- ordering (OtherModelTests) ---------------------------------------------------------------------------------
@model struct DimOrdMissing
    Meta(table = "dim_ord_missing", ordering = ["relation"])
end
@model struct DimOrdRel
    parent = ForeignKey(DimOk, on_delete = :CASCADE, related_name = :dim_ord_rels)
    Meta(table = "dim_ord_rel", ordering = ["parent__name", "parent__nope", "-parent_id"])
end
# --- columns (FieldNamesTests) ----------------------------------------------------------------------------------
@model struct DimColumns
    foo = IntegerField(db_column = "dup")
    bar = IntegerField(db_column = "dup")
    Meta(table = "dim_columns")
end
# --- reverse accessors and query names (AccessorClashTests, ReverseQueryNameClashTests, ExplicitRelatedNameClashTests) -
@model struct DimTarget
    model_set = IntegerField()
    clash = IntegerField()
    Meta(table = "dim_target")
end
@model struct DimModel
    rel = ForeignKey(DimTarget, on_delete = :CASCADE, related_name = :model_set)              # E302 (and E303: the query name is it too)
    Meta(table = "dim_model")
end
@model struct DimQName
    rel = ForeignKey(DimTarget, on_delete = :CASCADE, related_name = :ok_accessor, related_query_name = :clash)   # E303
    Meta(table = "dim_qname")
end
@model struct DimTarget2
    Meta(table = "dim_target2")
end
@model struct DimBoth
    foreign = ForeignKey(DimTarget2, on_delete = :CASCADE)                                       # test_clash_between_accessors: E304, E305
    m2m = ManyToManyField(DimTarget2)
    Meta(table = "dim_both")
end
@model struct DimHidden
    foreign = ForeignKey(DimTarget2, on_delete = :CASCADE, related_name = Symbol("+"))
    other = ForeignKey(DimTarget2, on_delete = :CASCADE, related_name = Symbol("+"))           # (hidden: no clash)
    Meta(table = "dim_hidden")
end
# No tables: the checks don't need them, and the models with bad names can't be migrated. They're registered only
# while their tests run (as Django's isolate_apps), so migrations and model scans elsewhere don't meet them.
const DIM_MODELS = Any[DimUtMissing, DimUtM2M, DimParent, DimChild, DimIdx, DimCons, DimOk, DimOrdMissing, DimOrdRel, DimColumns,
                       DimTarget, DimModel, DimQName, DimTarget2, DimBoth, through(DimBoth, :m2m), through(DimUtM2M, :m2m), DimHidden]
dim_unregister!() = (filter!(m -> !any(x -> x === m, DIM_MODELS), Juango.MODEL_LIST); Juango.invalidate_relations!())
dim_unregister!()
function with_dim_models(f)
    append!(Juango.MODEL_LIST, DIM_MODELS); Juango.invalidate_relations!()
    try
        f()
    finally
        dim_unregister!()
    end
end

@testset "django invalid_models_tests" begin
with_dim_models() do
    # test_pointing_to_missing_field (unique_together, indexes, constraints), test_pointing_to_m2m, test_pointing_to_non_local_field
    @test dim(DimUtMissing) == [("models.E012", "$(DIM)DimUtMissing: 'unique_together' refers to the nonexistent field 'missing_field'.")]
    @test dim(DimUtM2M) == [("models.E013", "$(DIM)DimUtM2M: 'unique_together' refers to a ManyToManyField 'm2m', but ManyToManyFields are not permitted in 'unique_together'.")]
    @test dim(DimChild) == [("models.E016", "$(DIM)DimChild: 'unique_together' refers to field 'field1' which is not local to model 'DimChild'.")]
    @test Juango.model_check_issues(DimChild)[1].hint == "This issue may be caused by multi-table inheritance."
    @test dim(DimIdx) == [("models.E012", "$(DIM)DimIdx: 'indexes' refers to the nonexistent field 'missing_field'.")]
    @test dim(DimCons) == [("models.E012", "$(DIM)DimCons: 'constraints' refers to the nonexistent field 'missing_field'.")]
    @test isempty(dim(DimOk))
    # test_ordering_pointing_to_missing_field, test_ordering_pointing_to_missing_related_field, test_ordering_pointing_to_related_model_pk
    @test dim(DimOrdMissing) == [("models.E015", "$(DIM)DimOrdMissing: 'ordering' refers to the nonexistent field, related field, or lookup 'relation'.")]
    @test dim(DimOrdRel) == [("models.E015", "$(DIM)DimOrdRel: 'ordering' refers to the nonexistent field, related field, or lookup 'parent__nope'.")]
    # test_db_column_clash
    @test dim(DimColumns) == [("models.E007", "$(DIM)DimColumns: Field 'bar' has column name 'dup' that is used by another field.")]
    # test_clash_between_accessors, AccessorClashTests, ReverseQueryNameClashTests
    @test dim(DimModel) == [("fields.E302", "Reverse accessor 'DimTarget.model_set' for '$(DIM)DimModel.rel' clashes with field name '$(DIM)DimTarget.model_set'."),
                            ("fields.E303", "Reverse query name for '$(DIM)DimModel.rel' clashes with field name '$(DIM)DimTarget.model_set'.")]
    @test Juango.model_check_issues(DimModel)[1].hint ==
          "Rename field '$(DIM)DimTarget.model_set', or add/change a related_name argument to the definition for field '$(DIM)DimModel.rel'."
    @test dim(DimQName) == [("fields.E303", "Reverse query name for '$(DIM)DimQName.rel' clashes with field name '$(DIM)DimTarget.clash'.")]
    @test dim(DimBoth) == [("fields.E304", "Reverse accessor 'DimTarget2.dimboth_set' for '$(DIM)DimBoth.foreign' clashes with reverse accessor for '$(DIM)DimBoth.m2m'."),
                           ("fields.E305", "Reverse query name for '$(DIM)DimBoth.foreign' clashes with reverse query name for '$(DIM)DimBoth.m2m'."),
                           ("fields.E304", "Reverse accessor 'DimTarget2.dimboth_set' for '$(DIM)DimBoth.m2m' clashes with reverse accessor for '$(DIM)DimBoth.foreign'."),
                           ("fields.E305", "Reverse query name for '$(DIM)DimBoth.m2m' clashes with reverse query name for '$(DIM)DimBoth.foreign'.")]
    @test isempty(dim(DimHidden))
    # manage.jl check reports them
    @test any(m -> m.id == "fields.E304" && occursin("DimBoth.foreign", m.msg), Juango.run_checks(; tags = [:models]))
end
    # not translated: the checks Juango makes when a model is defined (CharField max_length, DecimalField digits,
    # on_delete, through models, primary keys, ...), the database-specific checks (but DecimalFieldTests' below),
    # and custom fields' checks
end

# --- DecimalFieldTests (and model_fields' DecimalWithoutPrecision, inspectdb's decimal_field_no_precision) --------
# Without max_digits and decimal_places, a DecimalField is an unconstrained NUMERIC (PostgreSQL, SQLite); MySQL has
# none, so there the checks report fields.E130 and E132.
@model struct DimDecimalNoPrecision
    value = DecimalField()
    Meta(table = "dim_decimal_no_precision")
end
# (MySQL can't make its table; the model is unregistered after its checks there)
IS_MYSQL || (Juango.sync_models!([DimDecimalNoPrecision]); push!(PORT_MODELS, DimDecimalNoPrecision))
@testset "django invalid_models_tests: DecimalFieldTests" begin
    dec_issues(T) = [(m.id, m.msg) for m in Juango.decimal_precision_issues() if occursin("$(nameof(T)).", m.msg)]
    # test_both_attributes_omitted
    if IS_MYSQL
        @test dec_issues(DimDecimalNoPrecision) ==
              [("fields.E130", "$(DIM)DimDecimalNoPrecision.value: DecimalFields must define a 'decimal_places' attribute."),
               ("fields.E132", "$(DIM)DimDecimalNoPrecision.value: DecimalFields must define a 'max_digits' attribute.")]
        @test any(m -> m.id == "fields.E130", Juango.run_checks(; tags = [:models]))
        Juango.unregister_model!(DimDecimalNoPrecision)
    else
        @test isempty(dec_issues(DimDecimalNoPrecision))
        @test !any(m -> m.id in ("fields.E130", "fields.E132"), Juango.run_checks(; tags = [:models]))
    end
    # test_only_max_digits_defined, test_only_decimal_places_defined (fields.E135: refused when the model is made)
    e = try
        @eval @model struct DimDecimalOnlyDigits
            value = DecimalField(max_digits = 13)
        end
        nothing
    catch err
        err
    end
    @test e isa ArgumentError && occursin("max_digits and decimal_places must both be defined or both omitted", e.msg)
    @test_throws ArgumentError @eval @model struct DimDecimalOnlyPlaces
        value = DecimalField(decimal_places = 5)
    end
end
IS_MYSQL || @testset "django model_fields: DecimalFieldTests.test_decimalfield_without_precision" begin
    port_block() do
        # the column is a plain NUMERIC, of any precision
        b = Juango.backend()
        @test Juango.decimal_column_type(b, nothing, nothing) == "NUMERIC"
        value = Juango.Decimal("0.99")
        obj = create(DimDecimalNoPrecision; value = value)
        refresh!(obj)
        @test obj.value == value
        big = Juango.Decimal("12345678901234.123456")
        obj2 = create(DimDecimalNoPrecision; value = big)
        IS_POSTGRES && (refresh!(obj2); @test obj2.value == big)     # (SQLite keeps 15 digits, as Django's)
        # inspectdb: test_decimal_field_no_precision
        @test occursin("value = DecimalField()", Juango.inspectdb(["dim_decimal_no_precision"]))
    end
end
IS_MYSQL && @testset "django model_fields: DecimalField without precision on MySQL" begin
    @test_throws ArgumentError Juango.decimal_column_type(Juango.backend(), nothing, nothing)
end

# (#487) Meta options that aren't options are refused, as Django's "'class Meta' got invalid attribute(s)" (they were
# kept and did nothing: Meta(get_lastest_by = ...))
@testset "Meta: invalid options (#487)" begin
    @test_throws "DimBadMeta: 'class Meta' got invalid attribute(s): get_lastest_by" @eval @model struct DimBadMeta
        name = CharField(max_length = 10)
        Meta(table = "dim_bad_meta", get_lastest_by = "name")
    end
    @test Juango.modelmeta_or_nothing(DimBadMeta) === nothing
    # (Django's own names that Juango spells differently, or doesn't have)
    @test_throws "invalid attribute(s): abstract,db_table" @eval @model struct DimBadMeta2
        name = CharField(max_length = 10)
        Meta(db_table = "dim_bad_meta2", abstract = true)
    end
    @test_throws "use table" @eval @model struct DimBadMeta3
        name = CharField(max_length = 10)
        Meta(db_table = "dim_bad_meta3")
    end
    # an abstract model's options are checked in the models that inherit them
    @eval @abstract_model struct DimBadAbstract
        name = CharField(max_length = 10)
        Meta(ordering = ["name"], verbose_nme = "x")
    end
    @test_throws "invalid attribute(s): verbose_nme" @eval @model struct DimBadMeta4 <: DimBadAbstract
        Meta(table = "dim_bad_meta4")
    end
    # a package's own options (JuangoCMS's subpage_types, ...) are registered first
    Juango.register_meta_options!(@__MODULE__, :dim_custom_option)
    @eval @model struct DimCustomMeta
        name = CharField(max_length = 10)
        Meta(table = "dim_custom_meta", dim_custom_option = 3)
    end
    @test Juango.modelmeta(DimCustomMeta).extra[:dim_custom_option] == 3
end
