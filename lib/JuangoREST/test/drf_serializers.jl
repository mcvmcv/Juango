# DRF's plain Serializer and serializer fields (#539) and serializer options and hooks (#538), ported from Django REST
# framework's tests/test_fields.py, test_serializer.py, test_validation.py and test_model_serializer.py.
# julia --project=test lib/JuangoREST/test/drf_serializers.jl   (from Juango's root; see test/setup.jl)
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoREST
using JuangoREST: serializers, InvalidValue, run_validation
using UUIDs

struct DrfPoint; srid::Int; x::Float64; y::Float64; end

"A field's errors for a value (DRF's FieldValues.test_invalid_inputs), or :valid."
function drf_field_errors(f, x)
    try
        run_validation(f, x)
        :valid
    catch e
        e isa InvalidValue || rethrow()
        e.detail
    end
end
"Check a field as DRF's FieldValues does: valid inputs, invalid inputs and outputs."
function drf_field_values(f; valid = [], invalid = [], outputs = [])
    for (x, want) in valid
        got = try run_validation(f, x) catch e; e isa InvalidValue ? e.detail : rethrow() end
        @test isequal(got, want) || (got == want) || (println("valid input $(repr(x)): got $(repr(got)), want $(repr(want))"); false)
    end
    for (x, want) in invalid
        got = drf_field_errors(f, x)
        @test got == want || (println("invalid input $(repr(x)): got $(repr(got)), want $(repr(want))"); false)
    end
    for (x, want) in outputs
        got = JuangoREST.to_representation(f, x)
        @test isequal(got, want) || got == want || (println("output $(repr(x)): got $(repr(got)), want $(repr(want))"); false)
    end
end

@testset "DRF serializer fields (#539, test_fields)" begin
    # TestBooleanField / TestNullableBooleanField
    drf_field_values(serializers.BooleanField();
        valid = ["True" => true, "TRUE" => true, "tRuE" => true, "t" => true, "true" => true, "on" => true, "ON" => true, "False" => false,
                 "fALse" => false, "f" => false, "off" => false, "1" => true, "0" => false, 1 => true, 0 => false, true => true, false => false],
        invalid = ["foo" => ["Must be a valid boolean."], nothing => ["This field may not be null."], Any[] => ["Must be a valid boolean."],
                   Dict() => ["Must be a valid boolean."]],
        outputs = ["True" => true, "oFf" => false, 1 => true, 0 => false, "other" => true, Any[] => false, Dict() => false, [1] => true])
    drf_field_values(serializers.BooleanField(allow_null = true);
        valid = ["true" => true, "false" => false, "null" => nothing, nothing => nothing], invalid = ["foo" => ["Must be a valid boolean."]],
        outputs = ["null" => nothing, nothing => nothing, "other" => true])
    # TestCharField
    drf_field_values(serializers.CharField(); valid = [1 => "1", "abc" => "abc", 1.5 => "1.5"],
        invalid = [() => ["Not a valid string."], true => ["Not a valid string."], "" => ["This field may not be blank."]],
        outputs = [1 => "1", "abc" => "abc"])
    @test JuangoREST.to_internal_value(serializers.CharField(), " abc ") == "abc"
    @test JuangoREST.to_internal_value(serializers.CharField(trim_whitespace = false), " abc ") == " abc "
    @test drf_field_errors(serializers.CharField(allow_blank = false, trim_whitespace = true), "   ") == ["This field may not be blank."]
    @test run_validation(serializers.CharField(allow_blank = true), "   ") == ""
    for v in ("\0", "foo\0", "\0foo", "foo\0foo")
        @test drf_field_errors(serializers.CharField(), v) == ["Null characters are not allowed."]
    end
    @test drf_field_errors(serializers.CharField(max_length = 3), "abcd") == ["Ensure this field has no more than 3 characters."]
    @test drf_field_errors(serializers.CharField(min_length = 3), "ab") == ["Ensure this field has at least 3 characters."]
    @test drf_field_errors(serializers.CharField(min_length = 3, error_messages = Dict("min_length" => "Longer, {min_length}!")), "ab") == ["Longer, 3!"]
    raise_error(v) = throw(ValidationError("Raised error"))
    @test run_validation(serializers.CharField(validators = []), "example") == "example"
    @test drf_field_errors(serializers.CharField(validators = [raise_error]), "example") == ["Raised error"]
    # TestEmailField, TestRegexField, TestSlugField, TestURLField
    drf_field_values(serializers.EmailField(); valid = ["example@example.com" => "example@example.com", " example@example.com " => "example@example.com"],
                     invalid = ["examplecom" => ["Enter a valid email address."]])
    drf_field_values(serializers.RegexField("[a-z][0-9]"); valid = ["a9" => "a9"], invalid = ["A9" => ["This value does not match the required pattern."]])
    drf_field_values(serializers.RegexField(r"[a-z][0-9]"); valid = ["a9" => "a9"], invalid = ["A9" => ["This value does not match the required pattern."]])
    drf_field_values(serializers.SlugField(); valid = ["slug-99" => "slug-99"],
                     invalid = ["slug 99" => ["Enter a valid \"slug\" consisting of letters, numbers, underscores or hyphens."]])
    @test run_validation(serializers.SlugField(allow_unicode = true), "slug-99-Р") == "slug-99-Р"
    drf_field_values(serializers.URLField(); valid = ["http://example.com" => "http://example.com"], invalid = ["example.com" => ["Enter a valid URL."]])
    # TestUUIDField
    u = UUID("825d7aeb-05a9-45b5-a5b7-05df87923cda")
    drf_field_values(serializers.UUIDField();
        valid = ["825d7aeb-05a9-45b5-a5b7-05df87923cda" => u, "825d7aeb05a945b5a5b705df87923cda" => u,
                 "urn:uuid:213b7d9b-244f-410d-828c-dabce7a2615d" => UUID("213b7d9b-244f-410d-828c-dabce7a2615d"),
                 big"284758210125106368185219588917561929842" => UUID("d63a6fb6-88d5-40c7-a91c-9edf73283072")],
        invalid = ["825d7aeb-05a9-45b5-a5b7" => ["Must be a valid UUID."], (1, 2, 3) => ["Must be a valid UUID."]],
        outputs = [u => "825d7aeb-05a9-45b5-a5b7-05df87923cda"])
    for (fmt, out) in (("int", 0), ("hex_verbose", "00000000-0000-0000-0000-000000000000"), ("urn", "urn:uuid:00000000-0000-0000-0000-000000000000"),
                       ("hex", "0"^32))
        f = serializers.UUIDField(format = fmt)
        @test JuangoREST.to_representation(f, UUID(0)) == out && JuangoREST.to_internal_value(f, out) == UUID(0)
    end
    # TestIPAddressField and its IPv4/IPv6 forms
    drf_field_values(serializers.IPAddressField();
        valid = ["127.0.0.1" => "127.0.0.1", "2001:0db8:85a3:0042:1000:8a2e:0370:7334" => "2001:db8:85a3:42:1000:8a2e:370:7334",
                 "2001:cdba:0:0:0:0:3257:9652" => "2001:cdba::3257:9652"],
        invalid = ["127001" => ["Enter a valid IPv4 or IPv6 address."], "127.122.111.2231" => ["Enter a valid IPv4 or IPv6 address."],
                   "2001:::9652" => ["Enter a valid IPv4 or IPv6 address."], 1000 => ["Enter a valid IPv4 or IPv6 address."]])
    drf_field_values(serializers.IPAddressField(protocol = "IPv4"); valid = ["192.168.33.255" => "192.168.33.255"],
                     invalid = ["127001" => ["Enter a valid IPv4 address."]])
    # TestFilePathField
    f = serializers.FilePathField(@__DIR__)
    @test run_validation(f, joinpath(@__DIR__, basename(@__FILE__))) == joinpath(@__DIR__, basename(@__FILE__))
    @test drf_field_errors(f, "wrong_path") == ["\"wrong_path\" is not a valid path choice."]
    # TestIntegerField, TestMinMaxIntegerField, TestBigIntegerField
    drf_field_values(serializers.IntegerField(); valid = ["1" => 1, "0" => 0, 1 => 1, 1.0 => 1, 0.0 => 0, "1.0" => 1],
        invalid = [0.5 => ["A valid integer is required."], "abc" => ["A valid integer is required."], "0.5" => ["A valid integer is required."],
                   "inf" => ["A valid integer is required."], "nan" => ["A valid integer is required."], "1e400" => ["A valid integer is required."],
                   true => ["A valid integer is required."]],
        outputs = ["1" => 1, 1 => 1, 1.0 => 1])
    drf_field_values(serializers.IntegerField(min_value = 1, max_value = 3); valid = ["1" => 1, 3 => 3],
        invalid = [0 => ["Ensure this value is greater than or equal to 1."], 4 => ["Ensure this value is less than or equal to 3."],
                   "4" => ["Ensure this value is less than or equal to 3."]])
    drf_field_values(serializers.BigIntegerField(); valid = ["999999999999999999999999999" => big"999999999999999999999999999", -123 => -123],
        invalid = [0.5 => ["A valid biginteger is required."], "abc" => ["A valid biginteger is required."]])
    @test JuangoREST.to_representation(serializers.BigIntegerField(coerce_to_string = true), 1) == "1"
    # TestFloatField, TestMinMaxFloatField, the overflow
    drf_field_values(serializers.FloatField(); valid = ["1" => 1.0, 1 => 1.0, 0.0 => 0.0],
        invalid = ["abc" => ["A valid number is required."], "nan" => ["A valid number is required."], "inf" => ["A valid number is required."],
                   "1e400" => ["A valid number is required."], NaN => ["A valid number is required."], Inf => ["A valid number is required."]])
    drf_field_values(serializers.FloatField(min_value = 1, max_value = 3); valid = ["1" => 1, 3.0 => 3.0],
        invalid = [0.9 => ["Ensure this value is greater than or equal to 1."], "3.1" => ["Ensure this value is less than or equal to 3."]])
    @test drf_field_errors(serializers.FloatField(), factorial(big(171))) == ["Integer value too large to convert to float"]
    # TestDecimalField and its variants
    drf_field_values(serializers.DecimalField(max_digits = 3, decimal_places = 1);
        valid = ["12.3" => dec"12.3", "0.1" => dec"0.1", 10 => dec"10", 0 => dec"0", 12.3 => dec"12.3", 0.1 => dec"0.1", "2E+1" => dec"20", "0E+3" => dec"0"],
        invalid = [nothing => ["This field may not be null."], "" => ["A valid number is required."], " " => ["A valid number is required."],
                   "abc" => ["A valid number is required."], "12.345" => ["Ensure that there are no more than 3 digits in total."],
                   200000000000.0 => ["Ensure that there are no more than 3 digits in total."],
                   "0.01" => ["Ensure that there are no more than 1 decimal places."],
                   123 => ["Ensure that there are no more than 2 digits before the decimal point."],
                   "2E+2" => ["Ensure that there are no more than 2 digits before the decimal point."]],
        outputs = ["1" => "1.0", "0" => "0.0", "1.09" => "1.1", "0.04" => "0.0", 1 => "1.0", dec"1.09" => "1.1"])
    drf_field_values(serializers.DecimalField(max_digits = 3, decimal_places = 1, allow_null = true); valid = [nothing => nothing, "" => nothing, " " => nothing],
                     outputs = [nothing => ""])
    drf_field_values(serializers.DecimalField(max_digits = 3, decimal_places = 1, allow_null = true, coerce_to_string = false); outputs = [nothing => nothing])
    drf_field_values(serializers.DecimalField(max_digits = 3, decimal_places = 1, min_value = 10, max_value = 20);
        valid = ["10.0" => dec"10.0", "20.0" => dec"20.0"],
        invalid = ["9.9" => ["Ensure this value is greater than or equal to 10."], "20.1" => ["Ensure this value is less than or equal to 20."]])
    drf_field_values(serializers.DecimalField(max_value = 100, min_value = 0, decimal_places = 2, max_digits = nothing); valid = ["10" => dec"10.00"])
    drf_field_values(serializers.DecimalField(max_digits = 3, decimal_places = 1, coerce_to_string = false); outputs = [1.09 => 1.1, 0.04 => 0.0])
    @test JuangoREST.to_representation(serializers.DecimalField(max_digits = 5, decimal_places = 3, normalize_output = true), dec"1.000") == "1"
    override_settings(REST_FRAMEWORK = Dict("COERCE_DECIMAL_TO_STRING" => false)) do
        @test JuangoREST.to_representation(serializers.DecimalField(max_digits = 3, decimal_places = 1), dec"1.09") == 1.1
    end
    # TestDateField and its formats
    drf_field_values(serializers.DateField(); valid = ["2001-01-01" => Date(2001, 1, 1), Date(2001, 1, 1) => Date(2001, 1, 1)],
        invalid = ["abc" => ["Date has wrong format. Use one of these formats instead: YYYY-MM-DD."],
                   "2001-99-99" => ["Date has wrong format. Use one of these formats instead: YYYY-MM-DD."],
                   "2001-01" => ["Date has wrong format. Use one of these formats instead: YYYY-MM-DD."],
                   DateTime(2001, 1, 1, 12) => ["Expected a date but got a datetime."]],
        outputs = [Date(2001, 1, 1) => "2001-01-01", "2016-01-10" => "2016-01-10", "" => nothing])
    drf_field_values(serializers.DateField(input_formats = ["d u yyyy"]); valid = ["1 Jan 2001" => Date(2001, 1, 1)],
                     invalid = ["2001-01-01" => ["Date has wrong format. Use one of these formats instead: d u yyyy."]])
    drf_field_values(serializers.DateField(format = "dd u yyyy"); outputs = [Date(2001, 1, 1) => "01 Jan 2001"])
    drf_field_values(serializers.DateField(format = nothing); outputs = [Date(2001, 1, 1) => Date(2001, 1, 1)])
    # TestDateTimeField (naive, as Juango keeps them without USE_TZ)
    drf_field_values(serializers.DateTimeField(); valid = ["2001-01-01T13:00" => DateTime(2001, 1, 1, 13), "2001-01-01 13:00" => DateTime(2001, 1, 1, 13)],
        invalid = ["abc" => ["Datetime has wrong format. Use one of these formats instead: YYYY-MM-DDThh:mm[:ss[.uuuuuu]][+HH:MM|-HH:MM|Z]."],
                   "2001-99-99T99:00" => ["Datetime has wrong format. Use one of these formats instead: YYYY-MM-DDThh:mm[:ss[.uuuuuu]][+HH:MM|-HH:MM|Z]."],
                   Date(2001, 1, 1) => ["Expected a datetime but got a date."]],
        outputs = ["2001-01-01T00:00:00" => "2001-01-01T00:00:00", "" => nothing])
    drf_field_values(serializers.DateTimeField(format = "HH:MM dd/mm/yyyy"); outputs = [DateTime(2001, 1, 1, 13) => "13:00 01/01/2001"])
    # TestTimeField
    drf_field_values(serializers.TimeField(); valid = ["13:00" => Time(13), Time(13) => Time(13)],
        invalid = ["abc" => ["Time has wrong format. Use one of these formats instead: hh:mm[:ss[.uuuuuu]]."],
                   "99:99" => ["Time has wrong format. Use one of these formats instead: hh:mm[:ss[.uuuuuu]]."]],
        outputs = [Time(13) => "13:00:00", Time(0) => "00:00:00", "00:00:00" => "00:00:00", "" => nothing])
    # TestDurationField, TestMinMaxDurationField, the formats
    d3 = Day(3) + Hour(8) + Minute(32) + Second(1) + Microsecond(123)
    us(p) = Juango.duration_us(p)
    df = serializers.DurationField()
    @test us(run_validation(df, "13")) == us(Second(13)) && us(run_validation(df, "3 08:32:01.000123")) == us(d3)
    @test us(run_validation(df, "08:01")) == us(Minute(8) + Second(1)) && us(run_validation(df, 3600)) == us(Hour(1))
    @test drf_field_errors(df, "abc") == ["Duration has wrong format. Use one of these formats instead: [DD] [HH:[MM:]]ss[.uuuuuu]."]
    @test drf_field_errors(df, "1000000000 00") == ["The number of days must be between -999999999 and 999999999."]
    @test JuangoREST.to_representation(df, d3) == "3 08:32:01.000123"
    @test JuangoREST.to_representation(serializers.DurationField(format = "iso-8601"), d3) == "P3DT08H32M01.000123S"
    @test JuangoREST.to_representation(serializers.DurationField(format = nothing), Day(1)) == Day(1)
    @test_throws ArgumentError serializers.DurationField(format = "unknown")
    @test_throws ArgumentError serializers.DurationField(format = 123)
    mm = serializers.DurationField(min_value = Day(1), max_value = Day(4))
    @test us(run_validation(mm, 86401)) == us(Day(1) + Second(1))
    @test drf_field_errors(mm, 3600) == ["Ensure this value is greater than or equal to 1 day, 0:00:00."]
    @test drf_field_errors(mm, "4 08:32:01.000123") == ["Ensure this value is less than or equal to 4 days, 0:00:00."]
    # TestChoiceField and the choices' forms (TestChoiceFieldChoicesValidate)
    cf = serializers.ChoiceField(["poor" => "Poor quality", "medium" => "Medium quality", "good" => "Good quality"])
    drf_field_values(cf; valid = ["poor" => "poor", "good" => "good"], invalid = ["amazing" => ["\"amazing\" is not a valid choice."]],
                     outputs = ["good" => "good", "" => "", "amazing" => "amazing"])
    @test run_validation(serializers.ChoiceField(["poor" => "Poor"]; allow_blank = true), "") == ""
    @test run_validation(serializers.ChoiceField([1, 2, 3]; allow_null = true), nothing) === nothing
    @test run_validation(serializers.ChoiceField([0 => "Small", 1 => "Medium"]), 0) == 0
    @test run_validation(serializers.ChoiceField([0 => "Small", 1 => "Medium"]), "1") == 1
    @test run_validation(serializers.ChoiceField(["Category" => [1 => "First", 2 => "Second"], 4 => "Fourth"]), 2) == 2
    @test run_validation(serializers.ChoiceField(["Category" => [1 => "First", 2 => "Second"], 3, 4 => "Fourth"]), 3) == 3
    # TestMultipleChoiceField, TestEmptyMultipleChoiceField
    mc = serializers.MultipleChoiceField(["aircon" => "AirCon", "manual" => "Manual drive", "diesel" => "Diesel"])
    drf_field_values(mc; valid = [() => [], ("aircon",) => ["aircon"], ("aircon", "aircon") => ["aircon"], ("manual", "aircon") => ["manual", "aircon"]],
        invalid = ["abc" => ["Expected a list of items but got type \"str\"."], ("aircon", "incorrect") => ["\"incorrect\" is not a valid choice."]],
        outputs = [["aircon", "manual", "aircon"] => ["aircon", "manual"]])
    @test drf_field_errors(serializers.MultipleChoiceField(["a", "b"]; allow_empty = false), []) == ["This selection may not be empty."]
    # TestListField, TestNestedListField, TestEmptyListField, TestListFieldLengthLimit, TestUnvalidatedListField
    lf = serializers.ListField(child = serializers.IntegerField())
    drf_field_values(lf; valid = [[1, 2, 3] => [1, 2, 3], ["1", "2", "3"] => [1, 2, 3], [] => []],
        invalid = ["not a list" => ["Expected a list of items but got type \"str\"."],
                   [1, 2, "error", "error"] => Dict(2 => ["A valid integer is required."], 3 => ["A valid integer is required."]),
                   Dict("one" => "two") => ["Expected a list of items but got type \"dict\"."]],
        outputs = [[1, 2, 3] => [1, 2, 3], ["1", "2", "3"] => [1, 2, 3]])
    @test_throws ArgumentError serializers.ListField(child = serializers.IntegerField(source = "other"))
    @test_throws ArgumentError serializers.DictField(child = serializers.CharField(source = "other"))
    drf_field_values(serializers.ListField(child = serializers.ListField(child = serializers.IntegerField()));
        valid = [[[1, 2], [3]] => [[1, 2], [3]], [[]] => [[]]],
        invalid = [["not a list"] => Dict(0 => ["Expected a list of items but got type \"str\"."]),
                   [[1, 2, "error"], ["error"]] => Dict(0 => Dict(2 => ["A valid integer is required."]), 1 => Dict(0 => ["A valid integer is required."]))])
    @test drf_field_errors(serializers.ListField(child = serializers.IntegerField(), allow_empty = false), []) == ["This list may not be empty."]
    lim = serializers.ListField(child = serializers.IntegerField(), min_length = 3, max_length = 4)
    @test drf_field_errors(lim, (0, 1)) == ["Ensure this field has at least 3 elements."]
    @test drf_field_errors(lim, (0, 1, 2, 3, 4, 5)) == ["Ensure this field has no more than 4 elements."]
    drf_field_values(serializers.ListField(); valid = [Any[1, "2", true, [4, 5, 6]] => Any[1, "2", true, [4, 5, 6]]],
                     invalid = ["not a list" => ["Expected a list of items but got type \"str\"."]])
    # TestDictField, TestHStoreField
    dcf = serializers.DictField(child = serializers.CharField())
    drf_field_values(dcf; valid = [Dict("a" => 1, "b" => "2", 3 => 3) => Dict("a" => "1", "b" => "2", "3" => "3"), Dict() => Dict()],
        invalid = [Dict("a" => 1, "b" => nothing, "c" => nothing) => Dict("b" => ["This field may not be null."], "c" => ["This field may not be null."]),
                   "not a dict" => ["Expected a dictionary of items but got type \"str\"."]],
        outputs = [Dict("a" => 1, "b" => "2", 3 => 3) => Dict("a" => "1", "b" => "2", "3" => "3")])
    @test run_validation(serializers.DictField(allow_null = true), nothing) === nothing
    @test drf_field_errors(serializers.DictField(allow_empty = false), Dict()) == ["This dictionary may not be empty."]
    @test run_validation(serializers.HStoreField(), Dict("a" => 1, "b" => nothing)) == Dict("a" => "1", "b" => nothing)
    # TestJSONField, TestBinaryJSONField
    j = Dict("a" => 1, "b" => Any["some", "list", true, 1.23], "3" => nothing)
    drf_field_values(serializers.JSONField(); valid = [j => j], invalid = [Dict("a" => Set()) => ["Value must be valid JSON."], Dict("a" => Inf) => ["Value must be valid JSON."]],
                     outputs = [j => j])
    @test run_validation(serializers.JSONField(binary = true), "{\"a\": 1}") == Dict("a" => 1)
    @test drf_field_errors(serializers.JSONField(binary = true), "{\"a\"") == ["Value must be valid JSON."]
    @test JuangoREST.to_representation(serializers.JSONField(binary = true), Dict("a" => 1)) == "{\"a\":1}"
    # TestEmpty / TestReadOnly / TestWriteOnly / TestInitial basics
    @test drf_field_errors(serializers.IntegerField(), JuangoREST.NO_VALUE) == ["This field is required."]
    @test_throws JuangoREST.SkipFieldValue run_validation(serializers.IntegerField(required = false), JuangoREST.NO_VALUE)
    @test run_validation(serializers.IntegerField(default = 123), JuangoREST.NO_VALUE) == 123
    @test run_validation(serializers.IntegerField(default = () -> 7), JuangoREST.NO_VALUE) == 7
    @test_throws ArgumentError serializers.IntegerField(read_only = true, write_only = true)
    @test_throws ArgumentError serializers.IntegerField(read_only = true, required = true)
    @test_throws ArgumentError serializers.IntegerField(required = true, default = 1)
end

@testset "DRF Serializer (#539, test_serializer and test_validation)" begin
    S = Serializer(char = serializers.CharField(), integer = serializers.IntegerField())
    # TestSerializer
    ser = S(data = Dict("char" => "abc", "integer" => 123))
    @test is_valid(ser) && ser.validated_data == Dict(:char => "abc", :integer => 123)
    @test ser.data == Dict("char" => "abc", "integer" => 123) && ser.errors == Dict()
    ser = S(data = Dict("char" => "abc"))
    @test !is_valid(ser) && ser.validated_data == Dict() && ser.data == Dict("char" => "abc") && ser.errors == Dict("integer" => ["This field is required."])
    ser = S(data = [Dict("char" => "abc")])
    @test !is_valid(ser) && ser.data == Dict() && ser.errors == Dict("non_field_errors" => ["Invalid data. Expected a dictionary, but got list."])
    ser = S(data = Dict("char" => "abc"); partial = true)
    @test is_valid(ser) && ser.validated_data == Dict(:char => "abc")
    @test S().data == Dict("char" => "", "integer" => nothing)
    @test_throws JuangoREST.MissingAttribute S((; other = 1)).data
    ser = S(data = nothing)
    @test !is_valid(ser) && ser.errors == Dict("non_field_errors" => ["No data provided"])
    @test S(data = Dict(:char => "abc", :integer => 123)) |> is_valid                      # (Symbol keys too)
    # every field's errors at once, DRF's shape, and a ValidationError from is_valid(...; raise_exception = true)
    ser = S(data = Dict("char" => "", "integer" => "x"))
    @test !is_valid(ser) && ser.errors == Dict("char" => ["This field may not be blank."], "integer" => ["A valid integer is required."])
    @test_throws ValidationError is_valid(S(data = Dict()); raise_exception = true)
    # Test4606Regression: many = true raises too
    S2 = Serializer(name = serializers.CharField(required = true), choices = serializers.CharField(required = true))
    @test_throws APIException is_valid(S2(data = [Dict("name" => "liz")]; many = true); raise_exception = true)
    # custom to_internal_value (TestSerializer.test_custom_to_internal_value), with sources
    PointS = Serializer(longitude = serializers.FloatField(source = "x"), latitude = serializers.FloatField(source = "y"),
                        to_internal_value = (attrs, data) -> DrfPoint(4326, attrs[:x], attrs[:y]))
    ser = PointS(data = Dict("longitude" => 6.958307, "latitude" => 50.941357))
    @test is_valid(ser) && ser.validated_data isa DrfPoint && ser.validated_data.x == 6.958307 && ser.validated_data.srid == 4326
    # TestValidateMethod
    V1 = Serializer(S; validate = attrs -> throw(ValidationError("Non field error")))
    ser = V1(data = Dict("char" => "abc", "integer" => 123))
    @test !is_valid(ser) && ser.errors == Dict("non_field_errors" => ["Non field error"])
    V2 = Serializer(S; validate = attrs -> throw(ValidationError(Dict(:char => ["Field error"]))))
    ser = V2(data = Dict("char" => "abc", "integer" => 123))
    @test !is_valid(ser) && ser.errors == Dict("char" => ["Field error"])
    override_settings(REST_FRAMEWORK = Dict("NON_FIELD_ERRORS_KEY" => "__all__")) do
        ser = V1(data = Dict("char" => "abc", "integer" => 123))
        @test !is_valid(ser) && ser.errors == Dict("__all__" => ["Non field error"])
    end
    # validate changing the data, validate_<field> (test_validation's ShouldValidate... and TestAvoidValidation)
    V3 = Serializer(S; validate_char = v -> (length(v) < 3 && throw(ValidationError("Minimum 3 characters.")); uppercase(v)),
                    validate = (attrs, instance) -> (attrs[:integer] += 1; nothing))
    ser = V3(data = Dict("char" => "fo", "integer" => 1))
    @test !is_valid(ser) && ser.errors == Dict("char" => ["Minimum 3 characters."])
    ser = V3(data = Dict("char" => "foo", "integer" => 1))
    @test is_valid(ser) && ser.validated_data == Dict(:char => "FOO", :integer => 2)
    Avoid = Serializer(foo = serializers.CharField(), validate_foo = v -> throw(ValidationError("foo invalid")),
                       validate = a -> throw(ValidationError("serializer invalid")))
    ser = Avoid(data = "invalid data")
    @test !is_valid(ser) && ser.errors == Dict("non_field_errors" => ["Invalid data. Expected a dictionary, but got str."])
    # TestBaseSerializer-ish: to_representation hook; many = true
    Email = Serializer(id = serializers.IntegerField(), name = serializers.CharField(), domain = serializers.CharField(),
                       to_representation = (d, obj) -> Dict("id" => d["id"], "email" => d["name"] * "@" * d["domain"]))
    @test Email(Dict("id" => 1, "name" => "tom", "domain" => "example.com")).data == Dict("id" => 1, "email" => "tom@example.com")
    @test Email([Dict("id" => 1, "name" => "tom", "domain" => "example.com"), Dict("id" => 2, "name" => "ann", "domain" => "example.com")]; many = true).data ==
          [Dict("id" => 1, "email" => "tom@example.com"), Dict("id" => 2, "email" => "ann@example.com")]
    ser = S(data = [Dict("char" => "a", "integer" => 1), Dict("char" => "b", "integer" => 2)]; many = true)
    @test is_valid(ser) && ser.validated_data == [Dict(:char => "a", :integer => 1), Dict(:char => "b", :integer => 2)]
    ser = S(data = [Dict("char" => "a", "integer" => 1), Dict("char" => "b")]; many = true)
    @test !is_valid(ser) && ser.errors == [Dict(), Dict("integer" => ["This field is required."])]
    ser = S(data = Dict("char" => "a"); many = true)
    @test !is_valid(ser) && ser.errors == Dict("non_field_errors" => ["Expected a list of items but got type \"dict\"."])
    @test !is_valid(S(data = []; many = true, allow_empty = false))
    @test S(data = []; many = true, allow_empty = false) |> (b -> (is_valid(b); b.errors == Dict("non_field_errors" => ["This list may not be empty."])))
    @test S(data = [Dict("char" => "a", "integer" => 1)] ; many = true, max_length = 0) |> (b -> (is_valid(b); b.errors == Dict("non_field_errors" => ["Ensure this field has no more than 0 elements."])))
    # TestStarredSource: nested serializers on the whole object
    N1 = Serializer(a = serializers.IntegerField(), b = serializers.IntegerField())
    N2 = Serializer(c = serializers.IntegerField(), d = serializers.IntegerField())
    Star = Serializer(nested1 = N1(source = "*"), nested2 = N2(source = "*"))
    nested = Dict("nested1" => Dict("a" => 1, "b" => 2), "nested2" => Dict("c" => 3, "d" => 4))
    ser = Star(data = nested)
    @test is_valid(ser) && ser.validated_data == Dict(:a => 1, :b => 2, :c => 3, :d => 4)
    @test Star(Dict("a" => 1, "b" => 2, "c" => 3, "d" => 4)).data == nested
    @test !is_valid(Serializer(nested = N1(source = "*", allow_null = true))(data = Dict("nested" => nothing)))
    Custom = serializers.Field(to_representation = o -> get(o, "foo", nothing), to_internal_value = d -> Dict(:foo => d), source = "*", allow_null = true)
    ser = Serializer(field = Custom)(data = Dict("field" => "bar"))
    @test is_valid(ser) && ser.validated_data == Dict(:foo => "bar")
    ser = Serializer(field = Custom)(data = Dict("field" => nothing))
    @test is_valid(ser) && ser.validated_data == Dict(:foo => nothing)
    # TestNotRequiredOutput, TestDefaultOutput, TestDefaultInclusions
    NR = Serializer(omitted = serializers.CharField(required = false), included = serializers.CharField())
    ser = NR(data = Dict("included" => "abc")); is_valid(ser)
    @test ser.data == Dict("included" => "abc")
    D = Serializer(has_default = serializers.CharField(default = "x"), has_default_callable = serializers.CharField(default = () -> "y"),
                   no_default = serializers.CharField())
    @test D(Dict("no_default" => "abc")).data == Dict("has_default" => "x", "has_default_callable" => "y", "no_default" => "abc")
    @test D((; no_default = "abc")).data == Dict("has_default" => "x", "has_default_callable" => "y", "no_default" => "abc")
    @test D(Dict("has_default" => "def", "has_default_callable" => "ghi", "no_default" => "abc")).data["has_default"] == "def"
    Dotted = Serializer(traversed = serializers.CharField(default = "x", source = "traversed.attr"))
    @test Dotted(Dict()).data == Dict("traversed" => "x") && Dotted(Dict("traversed" => Dict())).data == Dict("traversed" => "x")
    @test Dotted(Dict("traversed" => nothing)).data == Dict("traversed" => "x")
    @test Dotted(Dict("traversed" => Dict("attr" => "abc"))).data == Dict("traversed" => "abc")
    Multi = Serializer(c = serializers.CharField(default = "x", source = "a.b.c"))
    @test Multi(Dict("a" => Dict("b" => nothing))).data == Dict("c" => "x") && Multi(Dict("a" => Dict("b" => Dict("c" => "abc")))).data == Dict("c" => "abc")
    Inner = Serializer(a = serializers.CharField(default = "1"), c = serializers.CharField(default = "2", source = "b.c"))
    Outer = Serializer(nested = Inner)
    @test Outer(Dict("nested" => nothing)).data == Dict("nested" => nothing)
    @test Outer(Dict("nested" => Dict())).data == Dict("nested" => Dict("a" => "1", "c" => "2"))
    @test Outer(Dict("nested" => Dict("a" => "3", "b" => Dict("c" => "4")))).data == Dict("nested" => Dict("a" => "3", "c" => "4"))
    AN = Serializer(foo = serializers.CharField(), bar = serializers.CharField(source = "foo.bar", allow_null = true),
                    optional = serializers.CharField(required = false, allow_null = true))
    @test AN(Dict("foo" => nothing)).data == Dict("foo" => nothing, "bar" => nothing, "optional" => nothing)
    DI = Serializer(char = serializers.CharField(default = "abc"), integer = serializers.IntegerField())
    ser = DI(data = Dict("integer" => 456))
    @test is_valid(ser) && ser.validated_data == Dict(:char => "abc", :integer => 456)
    ser = DI((; char = "def", integer = 123); data = Dict("integer" => 456))
    @test is_valid(ser) && ser.validated_data == Dict(:char => "abc", :integer => 456)
    ser = DI((; char = "def", integer = 123); data = Dict("integer" => 456), partial = true)
    @test is_valid(ser) && ser.validated_data == Dict(:integer => 456)
    # a nested serializer that's not required, left out; a nested one's errors under its name
    Parent = Serializer(name = serializers.CharField(), nested = Serializer(x = serializers.CharField())(required = false))
    ser = Parent(data = Dict("name" => "test"))
    @test is_valid(ser) && ser.validated_data == Dict(:name => "test")
    ser = Parent(data = Dict("name" => "test", "nested" => Dict()))
    @test !is_valid(ser) && ser.errors == Dict("nested" => Dict("x" => ["This field is required."]))
    @test_throws APIException is_valid(ser; raise_exception = true)
    Many = Serializer(rows = Serializer(x = serializers.IntegerField())(many = true))
    ser = Many(data = Dict("rows" => [Dict("x" => 1), Dict("x" => "a")]))
    @test !is_valid(ser) && ser.errors == Dict("rows" => [Dict(), Dict("x" => ["A valid integer is required."])])
    ser = Many(data = Dict("rows" => [Dict("x" => 1)]))
    @test is_valid(ser) && ser.validated_data == Dict(:rows => [Dict(:x => 1)])
    @test Many(Dict("rows" => [Dict("x" => 5)])).data == Dict("rows" => [Dict("x" => 5)])
    # TestDeclaredFieldInheritance
    P = Serializer(f1 = serializers.CharField(), f2 = serializers.CharField())
    C = Serializer(P; f1 = nothing)
    @test length(P.fields) == 2 && length(C.fields) == 1 && length(Serializer(C).fields) == 1
    A = Serializer(Serializer(f1 = serializers.CharField(), f2 = serializers.CharField()); f3 = serializers.IntegerField())
    B = Serializer(f3 = serializers.CharField(), f4 = serializers.CharField())
    T = Serializer(A, B; f2 = serializers.IntegerField(), f5 = serializers.CharField())
    @test [n => f.kind for (n, f) in T.fields] == [:f1 => :char, :f2 => :int, :f3 => :int, :f4 => :char, :f5 => :char]
    @test_throws ArgumentError Serializer(f1 = "not a field")
    # TestSerializerMethodField, HiddenField, CurrentUserDefault, CreateOnlyDefault
    M = Serializer(example_field = serializers.SerializerMethodField(), get_example_field = o -> "ran get_example_field($(o["example_field"]))")
    @test M(Dict("example_field" => 123)).data == Dict("example_field" => "ran get_example_field(123)")
    @test Serializer(n = serializers.SerializerMethodField(o -> o.n * 2))((; n = 2)).data == Dict("n" => 4)
    H = Serializer(name = serializers.CharField(), owner = serializers.HiddenField(default = "me"),
                   stamp = serializers.CharField(default = serializers.CreateOnlyDefault("new")))
    ser = H(data = Dict("name" => "a", "owner" => "someone else"))
    @test is_valid(ser) && ser.validated_data == Dict(:name => "a", :owner => "me", :stamp => "new")
    @test H((; name = "a", owner = "x", stamp = "s")).data == Dict("name" => "a", "stamp" => "s")
    ser = H((; name = "a", owner = "x", stamp = "s"); data = Dict("name" => "b"))
    @test is_valid(ser) && ser.validated_data == Dict(:name => "b", :owner => "me")
    # saving: create and update hooks, the extras, none of them an error
    store = Dict{Int,Any}()
    Save = Serializer(S; create = attrs -> (store[attrs[:integer]] = attrs; attrs),
                      update = (inst, attrs) -> merge(inst, attrs))
    ser = Save(data = Dict("char" => "abc", "integer" => 1))
    @test is_valid(ser) && save!(ser; extra = true) == Dict(:char => "abc", :integer => 1, :extra => true) && haskey(store, 1)
    ser = Save(Dict(:char => "old", :integer => 2); data = Dict("char" => "new"), partial = true)
    @test is_valid(ser) && save!(ser) == Dict(:char => "new", :integer => 2)
    @test_throws ArgumentError (s = S(data = Dict("char" => "abc", "integer" => 1)); is_valid(s); save!(s))
    ser = Save(data = [Dict("char" => "a", "integer" => 5), Dict("char" => "b", "integer" => 6)]; many = true)
    @test is_valid(ser) && length(save!(ser)) == 2 && haskey(store, 5) && haskey(store, 6)
    ser = Save([Dict(:char => "x", :integer => 1)]; data = [Dict("char" => "a", "integer" => 5)], many = true)
    @test is_valid(ser)
    @test_throws ArgumentError save!(ser)
    # TestValidationErrorCode (the messages): a validate_<field>'s Juango ValidationError
    VE = Serializer(password = serializers.CharField(), validate_password = v -> throw(ValidationError("exc_msg %(p)s"; code = "exc_code", params = Dict("p" => "exc_param"))))
    ser = VE(data = Dict("password" => 123)); is_valid(ser)
    @test ser.errors == Dict("password" => ["exc_msg exc_param"])
    # QueryDict input (a form): empty and missing inputs as DRF reads them
    QS = Serializer(flag = serializers.BooleanField(), maybe = serializers.BooleanField(allow_null = true), n = serializers.IntegerField(required = false),
                    tags = serializers.ListField(child = serializers.CharField(), required = false), conf = serializers.JSONField(required = false))
    ser = QS(data = Juango.QueryDict("maybe=&n=&tags=a&tags=b&conf=%7B%22a%22%3A1%7D"))
    @test is_valid(ser) && ser.validated_data == Dict(:flag => false, :maybe => nothing, :tags => ["a", "b"], :conf => Dict("a" => 1))
    # the relations: by primary key, by a slug, as text
    port_block() do
        p1 = create(Group; name = "drf-g1"); p2 = create(Group; name = "drf-g2")
        R = Serializer(group = serializers.PrimaryKeyRelatedField(queryset = objects(Group)),
                       groups = serializers.SlugRelatedField(slug_field = :name, queryset = objects(Group), many = true),
                       label = serializers.StringRelatedField(source = "group"))
        ser = R(data = Dict("group" => p1.id, "groups" => ["drf-g1", "drf-g2"]))
        @test is_valid(ser) && ser.validated_data[:group].id == p1.id && [g.id for g in ser.validated_data[:groups]] == [p1.id, p2.id]
        ser = R(data = Dict("group" => 999999, "groups" => ["nope"]))
        @test !is_valid(ser) && ser.errors == Dict("group" => ["Invalid pk \"999999\" - object does not exist."], "groups" => ["Object with name=nope does not exist."])
        ser = R(data = Dict("group" => Dict(), "groups" => "drf-g1"))
        @test !is_valid(ser) && ser.errors == Dict("group" => ["Incorrect type. Expected pk value, received dict."],
                                                   "groups" => ["Expected a list of items but got type \"str\"."])
        @test R((; group = p1, groups = [p1, p2])).data == Dict("group" => p1.id, "groups" => ["drf-g1", "drf-g2"], "label" => string(p1))
        @test_throws ArgumentError serializers.PrimaryKeyRelatedField()
    end
end
