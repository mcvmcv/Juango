# Django's test_exceptions tests (test_validation_error.py), ported (#227): a ValidationError's messages, equality and
# hash, which ignore the order of messages and fields.
# julia --project=test test/django_test_exceptions.jl   (see setup.jl; no database needed)
#
# A ValidationError keeps each message's template, code and params (e.details, Django's error_list), nested too (#311).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "django test_exceptions: TestValidationError" begin
    VE = Juango.ValidationError
    # test_messages_concatenates_error_dict_values
    md = Dict{String,Any}()
    @test sort(VE(md).messages) == String[]
    md["field1"] = ["E1", "E2"]
    @test sort(VE(md).messages) == ["E1", "E2"]
    md["field2"] = ["E3", "E4"]
    @test sort(VE(md).messages) == ["E1", "E2", "E3", "E4"]
    # test_eq / test_hash
    e1, e2, e3 = VE("message"), VE("message"; code = "my_code1"), VE("message"; code = "my_code2")
    e4 = VE("error %(parm1)s %(parm2)s"; code = "my_code1", params = Dict("parm1" => "val1", "parm2" => "val2"))
    e5, e6 = VE(Dict("field1" => "message", "field2" => "other")), VE(Dict("field1" => "message"))
    e7 = VE([VE(Dict("field1" => "field error", "field2" => "other")), "message"])
    for f in (==, (a, b) -> hash(a) == hash(b))
        @test f(e1, VE("message")) && !f(e1, VE("message2")) && !f(e1, e2) && !f(e1, e4) && !f(e1, e5) && !f(e1, e6) && !f(e1, e7)
        @test f(e2, VE("message"; code = "my_code1")) && !f(e2, VE("other"; code = "my_code1")) && !f(e2, e3) && !f(e2, e4) && !f(e2, e5)
        @test f(e4, VE("error %(parm1)s %(parm2)s"; code = "my_code1", params = Dict("parm2" => "val2", "parm1" => "val1")))
        @test !f(e4, VE("error %(parm1)s %(parm2)s"; code = "my_code2", params = Dict("parm1" => "val1", "parm2" => "val2")))
        @test !f(e4, VE("error %(parm1)s %(parm2)s"; code = "my_code1", params = Dict("parm2" => "val2")))
        @test !f(e4, VE("error %(parm1)s %(parm2)s"; code = "my_code1", params = Dict("parm2" => "val1", "parm1" => "val2")))
        @test f(e5, VE(Dict("field1" => "message", "field2" => "other"))) && f(e5, VE(Dict("field2" => "other", "field1" => "message")))
        @test !f(e5, VE(Dict("field1" => "message", "field2" => "other2"))) && !f(e5, VE(Dict("field1" => "message", "field3" => "other"))) && !f(e5, e6)
        @test f(e7, VE(reverse(e7.messages)))                                # (messages ordering is ignored)
        @test !f(e7, VE(e7.messages[2:end]))
        # test_eq_nested
        ed = Dict{String,Any}("field1" => VE("error %(parm1)s %(parm2)s"; code = "my_code", params = Dict("parm1" => "val1", "parm2" => "val2")), "field2" => "other")
        @test f(VE(ed), VE(copy(ed)))
        @test !f(VE(ed), VE(merge(ed, Dict("field2" => "message"))))
    end
    # (#311: the template and params, and nested codes)
    @test e4 != VE("error val1 val2"; code = "my_code1")
    @test VE(["message"]) != VE([VE("message"; code = "my_code")])
    @test VE(["message"]) == VE([VE("message")])
    ed = Dict{String,Any}("field1" => VE("error %(parm1)s %(parm2)s"; code = "my_code", params = Dict("parm1" => "val1", "parm2" => "val2")), "field2" => "other")
    @test VE(ed) != VE(merge(ed, Dict("field1" => VE("error %(parm1)s val2"; code = "my_code", params = Dict("parm1" => "val1")))))
    @test VE(ed) != VE(merge(ed, Dict("field1" => VE("error %(parm1)s %(parm2)s"; code = "my_code", params = Dict("parm1" => "val1", "parm2" => "val3")))))
    @test VE(ed).details[:field1] == [Juango.ErrorDetail("error %(parm1)s %(parm2)s", "my_code", Dict("parm1" => "val1", "parm2" => "val2"))]
    @test VE(ed).errors[:field1] == ["error val1 val2"]
    # (a validator's nested errors: each replaced by the field's error_messages for its code, with its params)
    f = Juango.CharField(max_length = 20; error_messages = Dict("too_odd" => "Odd: %(v)s!"),
                         validators = [v -> throw(VE([VE("odd %(v)s"; code = "too_odd", params = Dict("v" => v)), VE("plain")]))])
    @test Juango.validator_errors(f, "x") == ["Odd: x!", "plain"]
end

# Django's validation/test_picklable.py (the error_list and message_dict it checks) and the codes a ValidationError
# keeps: error_list, error_dict, message, params, as Django's (#580)
@testset "django validation: error_list, error_dict, codes (#580)" begin
    VE = Juango.ValidationError
    e = VE("a"; code = "something")
    @test e.message == "a" && e.code == "something" && length(e.error_list) == 1 && e.error_list[1] == e && e.error_dict === nothing
    @test VE(e).message == "a" && VE(e).code == "something"
    e = VE(["a", "b"])
    @test [x.message for x in e.error_list] == ["a", "b"] && [x.message for x in VE(e).error_list] == ["a", "b"]
    e = VE([VE("a"), VE("b")])
    @test [x.message for x in e.error_list] == ["a", "b"]
    md = Dict("field1" => ["a", "b"], "field2" => ["c", "d"])
    @test VE(md).message_dict == Dict(:field1 => ["a", "b"], :field2 => ["c", "d"])
    # each message of error_list keeps its template, code and params
    e = VE([VE("Foo%(bar)s"; code = "foobar", params = Dict("bar" => "bar")), "plain"])
    @test [(x.message, x.code, x.params) for x in e.error_list] == [("Foo%(bar)s", "foobar", Dict("bar" => "bar")), ("plain", nothing, nothing)]
    @test e.messages == ["Foobar", "plain"] && e.code === nothing
    @test_throws ArgumentError e.message
    ed = VE(Dict("name" => VE("Too long"; code = "max_length"), "other" => ["x", VE("y"; code = "why")])).error_dict
    @test ed[:name][1].code == "max_length" && [x.code for x in ed[:other]] == [nothing, "why"]
    # a field's coded messages (its error_messages and validators) keep their codes through Field.clean's ValidationError
    err(f, v) = try Juango.clean(f, v); nothing catch x; x end
    e = err(Juango.CharField(), "")
    @test e.code == "required" && e.error_list[1].code == "required" && e.messages == ["This field is required."]
    e = err(Juango.CharField(max_length = 3), "abcde")
    @test e.code == "max_length" && e.message == "Ensure this value has at most %(max)d characters (it has %(len)d)." &&
          e.params["max"] == 3 && e.params["len"] == 5 && e.messages == ["Ensure this value has at most 3 characters (it has 5)."]
    e = err(Juango.ChoiceField(choices = [("a", "A")]), "z")
    @test e.code == "invalid_choice" && e.params["value"] == "z"
    e = err(Juango.IntegerField(), "x")
    @test e.code == "invalid"
    e = err(Juango.CharField(error_messages = Dict("required" => "Fill it in.")), "")
    @test e.code == "required" && e.messages == ["Fill it in."]
    e = err(Juango.CharField(validators = [v -> throw(VE("Bad %(v)s"; code = "bad", params = Dict("v" => v)))]), "x")
    @test e.code == "bad" && e.message == "Bad %(v)s" && e.params == Dict("v" => "x")
    e = err(Juango.EmailField(min_length = 10), "x")
    @test sort([x.code for x in e.error_list]) == ["invalid", "min_length"] && e.code === nothing
end
