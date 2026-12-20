# Plain serializers and serializer fields (#539) -----------------------------------------------------------------
#
# DRF's Serializer with declared fields, each a field of DRF's (in the `serializers` module, so they don't clash with
# Juango's model fields of the same names):
#
#     CommentSerializer = Serializer(email = serializers.EmailField(), content = serializers.CharField(max_length = 200),
#                                    created = serializers.DateTimeField(read_only = true),
#                                    validate_content = v -> (occursin("spam", v) && throw(ValidationError("No spam.")); v),
#                                    create = attrs -> Comment(; attrs...))
#     ser = CommentSerializer(data = Dict("email" => "leila@example.com", "content" => "foo bar"))
#     is_valid(ser) ? save!(ser) : ser.errors          # Dict("email" => ["Enter a valid email address."])
#     CommentSerializer(comment).data                   # Dict("email" => ..., "content" => ..., "created" => "2026-...")
#
# Errors are DRF's: {"field": ["message"]}, a Dict (or a list of them) for nested data, and NON_FIELD_ERRORS_KEY's for
# the rest. A field's `run_validation(field, data)` gives its value or throws `InvalidValue` with its errors.

"No value: a field without a default, or a key the data leaves out (DRF's `empty`)."
struct NoValue end
const NO_VALUE = NoValue()
Base.show(io::IO, ::NoValue) = print(io, "NO_VALUE")

"Thrown by a field to leave itself out of the validated data or the representation (DRF's SkipField)."
struct SkipFieldValue <: Exception end

"""
    InvalidValue(detail)

A field's or a serializer's errors (DRF's `serializers.ValidationError` and its `detail`): a list of messages, or a
Dict (field => errors) or list of them for nested data. `run_validation` throws it; hooks may throw it or Juango's
`ValidationError`.
"""
struct InvalidValue <: Exception
    detail::Any
end
Base.showerror(io::IO, e::InvalidValue) = print(io, "InvalidValue: ", e.detail)

"""
    JuangoREST.ErrorDetail(string, code = nothing)

One error message with its code (DRF's `ErrorDetail`, #580): it reads as the message (`== "message"`, the same hash),
and two are equal when their messages and codes are. The messages in `serializer.errors` are these: a field's
`"required"`, `"invalid"`, `"max_length"`..., a model's `"unique"`, and `"invalid"` for a message of your own without
one. `get_codes(errors)` and `get_full_details(errors)` give the codes.
"""
struct ErrorDetail <: AbstractString
    string::String
    code::Union{Nothing,String}
end
ErrorDetail(s::AbstractString, c = nothing; code = c) = ErrorDetail(String(s), code === nothing ? nothing : string(code))
Base.String(d::ErrorDetail) = d.string
Base.string(d::ErrorDetail) = d.string
Base.ncodeunits(d::ErrorDetail) = ncodeunits(d.string)
Base.codeunit(::ErrorDetail) = UInt8
Base.codeunit(d::ErrorDetail, i::Integer) = codeunit(d.string, i)
Base.isvalid(d::ErrorDetail, i::Integer) = isvalid(d.string, i)
Base.iterate(d::ErrorDetail, i::Integer = 1) = iterate(d.string, i)
Base.:(==)(a::ErrorDetail, b::ErrorDetail) = a.string == b.string && a.code == b.code
Base.hash(d::ErrorDetail, h::UInt) = hash(d.string, h)
Base.show(io::IO, d::ErrorDetail) = print(io, "ErrorDetail(string=", repr(d.string), ", code=", d.code === nothing ? "None" : repr(d.code), ")")
JSON.lower(d::ErrorDetail) = d.string

"""
Errors with each message an `ErrorDetail` (DRF's `_get_error_details`): a plain message gets `code`, a Juango coded
message (a field's error_messages, a model's validation) its own, in lists and Dicts as deep as they go.
"""
coded_errors(x, code = "invalid") =
    x isa ErrorDetail ? x : x isa Juango.CodedMessage ? ErrorDetail(String(x), isempty(x.code) ? code : x.code) :
    x isa AbstractString ? ErrorDetail(String(x), code) :
    x isa AbstractDict ? Dict{keytype(x),Any}(k => coded_errors(v, code) for (k, v) in x) :
    x isa Union{AbstractVector,Tuple} ? Any[coded_errors(v, code) for v in x] : x

"""
    get_codes(errors) / get_codes(exception)

The codes of errors as their shape (DRF's `get_codes`): `Dict("char" => ["required"], "integer" => ["required"])` for
`serializer.errors`, or for the exception `is_valid(...; raise_exception = true)` throws, or an `APIException`'s.
"""
get_codes(x) = x isa ErrorDetail ? x.code : x isa AbstractString ? "invalid" :
    x isa AbstractDict ? Dict{keytype(x),Any}(k => get_codes(v) for (k, v) in x) :
    x isa Union{AbstractVector,Tuple} ? Any[get_codes(v) for v in x] : x
"""
    get_full_details(errors) / get_full_details(exception)

Errors with each message as `Dict("message" => ..., "code" => ...)` (DRF's `get_full_details`).
"""
get_full_details(x) = x isa AbstractString ? Dict{String,Any}("message" => String(x), "code" => x isa ErrorDetail ? x.code : "invalid") :
    x isa AbstractDict ? Dict{keytype(x),Any}(k => get_full_details(v) for (k, v) in x) :
    x isa Union{AbstractVector,Tuple} ? Any[get_full_details(v) for v in x] : x

"`default = CurrentUserDefault()`: the request's user (DRF's CurrentUserDefault), from the serializer's `request`."
struct CurrentUserDefault end
"`default = CreateOnlyDefault(value)`: the default when an object is created, left out when one is updated (DRF's)."
struct CreateOnlyDefault
    default::Any
end

"""
A serializer field (DRF's serializer fields): made by `serializers.CharField(...)` and the rest, see `serializers`.
`kind` says which; the options every field takes are fields of their own, the others are in `opts`.
"""
mutable struct SerializerField
    kind::Symbol
    read_only::Bool
    write_only::Bool
    required::Bool
    default::Any
    initial::Any
    source::Union{Nothing,String}
    label::Union{Nothing,String}
    help_text::Union{Nothing,String}
    allow_null::Bool
    validators::Vector{Any}
    error_messages::Dict{String,String}
    opts::Dict{Symbol,Any}
end
function Base.show(io::IO, f::SerializerField)
    print(io, "serializers.", get(FIELD_TYPE_NAMES, f.kind, string(f.kind)), "(")
    f.read_only && print(io, "read_only=true")
    print(io, ")")
end

const FIELD_TYPE_NAMES = Dict(:custom => "Field", :readonly => "ReadOnlyField", :bool => "BooleanField", :char => "CharField",
    :email => "EmailField", :regex => "RegexField", :slug => "SlugField", :url => "URLField", :uuid => "UUIDField",
    :ip => "IPAddressField", :int => "IntegerField", :bigint => "BigIntegerField", :float => "FloatField", :decimal => "DecimalField",
    :datetime => "DateTimeField", :date => "DateField", :time => "TimeField", :duration => "DurationField", :choice => "ChoiceField",
    :multichoice => "MultipleChoiceField", :filepath => "FilePathField", :file => "FileField", :image => "ImageField",
    :list => "ListField", :dict => "DictField", :hstore => "HStoreField", :json => "JSONField", :hidden => "HiddenField",
    :method => "SerializerMethodField", :pk_related => "PrimaryKeyRelatedField", :slug_related => "SlugRelatedField",
    :string_related => "StringRelatedField", :nested => "Serializer", :model => "ModelField",
    :hyperlinked_related => "HyperlinkedRelatedField", :hyperlinked_identity => "HyperlinkedIdentityField")

const CHAR_KINDS = (:char, :email, :regex, :slug, :url, :ip)

"DRF's default messages, by field kind (`{name}` is filled in); `:base` for every field."
const FIELD_MESSAGES = Dict{Symbol,Dict{String,String}}(
    :base => Dict("required" => "This field is required.", "null" => "This field may not be null."),
    :bool => Dict("invalid" => "Must be a valid boolean."),
    :char => Dict("invalid" => "Not a valid string.", "blank" => "This field may not be blank.",
                  "max_length" => "Ensure this field has no more than {max_length} characters.",
                  "min_length" => "Ensure this field has at least {min_length} characters.",
                  "null_characters_not_allowed" => "Null characters are not allowed.",
                  "surrogate_characters_not_allowed" => "Surrogate characters are not allowed: U+{code_point}."),
    :email => Dict("invalid" => "Enter a valid email address."),
    :regex => Dict("invalid" => "This value does not match the required pattern."),
    :slug => Dict("invalid" => "Enter a valid \"slug\" consisting of letters, numbers, underscores or hyphens.",
                  "invalid_unicode" => "Enter a valid \"slug\" consisting of Unicode letters, numbers, underscores, or hyphens."),
    :url => Dict("invalid" => "Enter a valid URL."),
    :uuid => Dict("invalid" => "Must be a valid UUID."),
    :ip => Dict("invalid" => "Enter a valid IPv4 or IPv6 address."),
    :int => Dict("invalid" => "A valid integer is required.", "max_value" => "Ensure this value is less than or equal to {max_value}.",
                 "min_value" => "Ensure this value is greater than or equal to {min_value}.", "max_string_length" => "String value too large."),
    :bigint => Dict("invalid" => "A valid biginteger is required."),
    :float => Dict("invalid" => "A valid number is required.", "overflow" => "Integer value too large to convert to float"),
    :decimal => Dict("invalid" => "A valid number is required.",
                     "max_digits" => "Ensure that there are no more than {max_digits} digits in total.",
                     "max_decimal_places" => "Ensure that there are no more than {max_decimal_places} decimal places.",
                     "max_whole_digits" => "Ensure that there are no more than {max_whole_digits} digits before the decimal point."),
    :datetime => Dict("invalid" => "Datetime has wrong format. Use one of these formats instead: {format}.",
                      "date" => "Expected a datetime but got a date.", "overflow" => "Datetime value out of range."),
    :date => Dict("invalid" => "Date has wrong format. Use one of these formats instead: {format}.",
                  "datetime" => "Expected a date but got a datetime."),
    :time => Dict("invalid" => "Time has wrong format. Use one of these formats instead: {format}."),
    :duration => Dict("invalid" => "Duration has wrong format. Use one of these formats instead: {format}.",
                      "overflow" => "The number of days must be between {min_days} and {max_days}."),
    :choice => Dict("invalid_choice" => "\"{input}\" is not a valid choice."),
    :multichoice => Dict("not_a_list" => "Expected a list of items but got type \"{input_type}\".", "empty" => "This selection may not be empty."),
    :filepath => Dict("invalid_choice" => "\"{input}\" is not a valid path choice."),
    :file => Dict("required" => "No file was submitted.", "invalid" => "The submitted data was not a file. Check the encoding type on the form.",
                  "no_name" => "No filename could be determined.", "empty" => "The submitted file is empty.",
                  "max_length" => "Ensure this filename has at most {max_length} characters (it has {length})."),
    :image => Dict("invalid_image" => "Upload a valid image. The file you uploaded was either not an image or a corrupted image."),
    :list => Dict("not_a_list" => "Expected a list of items but got type \"{input_type}\".", "empty" => "This list may not be empty.",
                  "min_length" => "Ensure this field has at least {min_length} elements.",
                  "max_length" => "Ensure this field has no more than {max_length} elements."),
    :dict => Dict("not_a_dict" => "Expected a dictionary of items but got type \"{input_type}\".", "empty" => "This dictionary may not be empty."),
    :json => Dict("invalid" => "Value must be valid JSON."),
    :pk_related => Dict("required" => "This field is required.", "does_not_exist" => "Invalid pk \"{pk_value}\" - object does not exist.",
                        "incorrect_type" => "Incorrect type. Expected pk value, received {data_type}."),
    :slug_related => Dict("does_not_exist" => "Object with {slug_name}={value} does not exist.", "invalid" => "Invalid value."),
    :hyperlinked_related => Dict("required" => "This field is required.", "no_match" => "Invalid hyperlink - No URL match.",
                                 "incorrect_match" => "Invalid hyperlink - Incorrect URL match.",
                                 "does_not_exist" => "Invalid hyperlink - Object does not exist.",
                                 "incorrect_type" => "Incorrect type. Expected URL string, received {data_type}."),
    :nested => Dict("invalid" => "Invalid data. Expected a dictionary, but got {datatype}."),
    :many => Dict("not_a_list" => "Expected a list of items but got type \"{input_type}\".", "empty" => "This list may not be empty."),
)
# (the kinds that share another's messages, as DRF's subclasses inherit them)
const MESSAGE_PARENTS = Dict(:email => :char, :regex => :char, :slug => :char, :url => :char, :ip => :char, :bigint => :int,
                             :float => :int, :decimal => :int, :duration => :int, :multichoice => :choice, :filepath => :choice,
                             :image => :file, :hstore => :dict, :hyperlinked_identity => :hyperlinked_related)

"The message for error `code` of a field kind: its own, its parent kind's, then every field's."
function kind_message(kind::Symbol, code::AbstractString)
    k = kind
    while true
        m = get(get(FIELD_MESSAGES, k, Dict{String,String}()), code, nothing)
        m === nothing || return m
        haskey(MESSAGE_PARENTS, k) || break
        k = MESSAGE_PARENTS[k]
    end
    get(FIELD_MESSAGES[:base], code, "Invalid value.")
end
format_message(m::AbstractString, params) = (s = String(m); for (k, v) in pairs(params); s = replace(s, "{$k}" => string(v)); end; s)
"Field `f`'s message for `code` (its `error_messages` first), with `{name}`s filled in."
field_msg(f::SerializerField, code::AbstractString; params...) =
    ErrorDetail(format_message(get(f.error_messages, code, kind_message(f.kind === :model ? model_field_kind(f) : f.kind, code)), params), String(code))
"Fail with field `f`'s message for `code` (DRF's `self.fail`)."
field_fail(f::SerializerField, code::AbstractString; params...) = throw(InvalidValue(Any[field_msg(f, code; params...)]))

# --- making fields ------------------------------------------------------------------------------------------------

"""
    make_field(kind; read_only, write_only, required, default, initial, source, label, help_text, allow_null, validators,
               error_messages, opts...)

A serializer field (what `serializers.CharField(...)` and the rest call), with DRF's checks of the options every field
takes: not both `read_only` and `write_only`, not both `read_only` and `required`, not both `required` and a `default`.
Without `required`, a field is required unless it has a default or is read-only, as DRF's.
"""
function make_field(kind::Symbol; read_only::Bool = false, write_only::Bool = false, required = nothing, default = NO_VALUE,
                    initial = NO_VALUE, source = nothing, label = nothing, help_text = nothing, allow_null::Bool = false,
                    validators = Any[], error_messages = nothing, style = nothing, opts...)
    read_only && write_only && throw(ArgumentError("May not set both `read_only` and `write_only`"))
    read_only && required === true && throw(ArgumentError("May not set both `read_only` and `required`"))
    required === true && default !== NO_VALUE && throw(ArgumentError("May not set both `required` and `default`"))
    req = required === nothing ? default === NO_VALUE && !read_only : Bool(required)
    em = Dict{String,String}(string(k) => string(v) for (k, v) in pairs(something(error_messages, Dict{String,String}())))
    o = Dict{Symbol,Any}(k => v for (k, v) in pairs(opts))
    o[:style] = style
    f = SerializerField(kind, read_only, write_only, req, default, initial, source === nothing ? nothing : string(source),
                        label === nothing ? nothing : string(label), help_text === nothing ? nothing : string(help_text), allow_null,
                        collect(Any, validators), em, o)
    setup_field!(f)
    f
end

"A kind's own setup: the validators DRF's field classes add, and their options checked."
function setup_field!(f::SerializerField)
    k, o = f.kind, f.opts
    if k === :email
        push!(f.validators, Juango.EmailValidator(message = field_msg(f, "invalid")))
    elseif k === :regex
        rx = o[:regex]
        push!(f.validators, Juango.RegexValidator(rx isa Regex ? rx : Regex(string(rx)); message = field_msg(f, "invalid")))
    elseif k === :slug
        push!(f.validators, get(o, :allow_unicode, false) ? Juango.RegexValidator(r"^[-\p{L}\p{N}_]+\z"; message = field_msg(f, "invalid_unicode")) :
                                                           Juango.RegexValidator(r"^[-a-zA-Z0-9_]+\z"; message = field_msg(f, "invalid")))
    elseif k === :url
        push!(f.validators, Juango.URLValidator(message = field_msg(f, "invalid")))
    elseif k === :ip
        o[:protocol] = lowercase(string(get(o, :protocol, "both")))
    elseif k === :uuid
        fmt = string(get(o, :format, "hex_verbose"))
        fmt in ("hex_verbose", "hex", "int", "urn") ||
            throw(ArgumentError("Invalid format for uuid representation. Must be one of \"hex_verbose\", \"hex\", \"int\", \"urn\""))
        o[:format] = fmt
    elseif k === :duration && haskey(o, :format)
        check_duration_format(o[:format])
    elseif k in (:choice, :multichoice)
        o[:choice_pairs] = flat_choices(o[:choices])
    elseif k === :filepath
        o[:choice_pairs] = ser_filepath_choices(o)
    elseif k in (:list, :dict, :hstore)
        c = get(o, :child, nothing)
        k === :hstore && c === nothing && (c = make_field(:char; allow_blank = true, allow_null = true))
        c === nothing || (c = as_declared(c))
        c !== nothing && c.source !== nothing && throw(ArgumentError(
            "The `source` argument is not meaningful when applied to a `child=` field. Remove `source=` from the field declaration."))
        o[:child] = c
    elseif k === :hidden
        f.default === NO_VALUE && throw(ArgumentError("HiddenField needs a default"))
        f.write_only = true
    elseif k in (:method, :readonly, :string_related)
        f.read_only = true; f.required = false
        k === :method && (f.source = "*")
    elseif k === :hyperlinked_identity
        f.read_only = true; f.required = false; f.source = "*"
    elseif k in (:pk_related, :slug_related, :hyperlinked_related)
        get(o, :queryset, nothing) === nothing && !f.read_only && throw(ArgumentError(
            "Relational field must provide a `queryset` argument, override `get_queryset`, or set read_only=`True`."))
    end
    f
end

"A declared field: a `SerializerField`, or a serializer as a nested one (`S`, `S(many = true)`), else `nothing`."
as_declared(x::SerializerField) = x
as_declared(x::BaseSerializer) = make_field(:nested; serializer = x, many = false)
as_declared(x) = nothing

"Choices as (value => label) pairs, groups flattened: values, `value => label`, `(value, label)`, `group => [...]`."
function flat_choices(choices)
    cs = choices isa Function ? choices() : choices
    out = Pair{Any,Any}[]
    for c in (cs isa AbstractDict ? collect(pairs(cs)) : cs)
        if c isa Pair || (c isa Tuple && length(c) == 2)
            v, l = c isa Pair ? (c.first, c.second) : (c[1], c[2])
            if l isa Union{AbstractVector,Tuple} && !(l isa AbstractString)
                append!(out, flat_choices(l))
            else
                push!(out, v => l)
            end
        else
            push!(out, c => c)
        end
    end
    out
end

"The paths a FilePathField offers: files (and/or folders) under `path` matching `match`, `recursive` or not."
function ser_filepath_choices(o)
    root = string(o[:path]); rx = get(o, :match, nothing)
    files, folders, rec = get(o, :allow_files, true), get(o, :allow_folders, false), get(o, :recursive, false)
    rx = rx === nothing ? nothing : rx isa Regex ? rx : Regex(string(rx))
    out = Pair{Any,Any}[]
    keep(name) = rx === nothing || occursin(rx, name)
    if rec
        for (dir, ds, fs) in walkdir(root)
            files && foreach(n -> keep(n) && push!(out, joinpath(dir, n) => relpath(joinpath(dir, n), root)), sort(fs))
            folders && foreach(n -> keep(n) && push!(out, joinpath(dir, n) => relpath(joinpath(dir, n), root)), sort(ds))
        end
    else
        for n in sort(readdir(root))
            p = joinpath(root, n)
            ((files && isfile(p)) || (folders && isdir(p))) && keep(n) && push!(out, p => n)
        end
    end
    out
end

function check_duration_format(fmt)
    fmt === nothing && return
    fmt isa AbstractString || throw(ArgumentError("duration format must be either str or `nothing`, not $(typeof(fmt))"))
    lowercase(fmt) in ("django", "iso-8601") ||
        throw(ArgumentError("Unknown duration format provided, got '$fmt' while expecting 'django', 'iso-8601' or `nothing`."))
end

# --- validating one field -----------------------------------------------------------------------------------------

bound_partial(b) = b === nothing ? false : getfield(b, :partial)
bound_context(b) = b === nothing ? Dict{Symbol,Any}() : getfield(b, :context)

"A field's default (DRF's get_default): skipped without one, or on a partial update."
function field_default(f::SerializerField, b = nothing)
    (f.default === NO_VALUE || bound_partial(b)) && throw(SkipFieldValue())
    ser_default_value(f.default, f, b)
end
function ser_default_value(d, f, b)
    d isa CurrentUserDefault && return api_user(bound_context(b)[:request])
    if d isa CreateOnlyDefault
        b !== nothing && getfield(b, :instance) !== nothing && throw(SkipFieldValue())
        return ser_default_value(d.default, f, b)
    end
    (d isa Function || d isa Type) && return applicable(d) ? d() : d(bound_context(b))
    d
end

"""
    run_validation(field, data = NO_VALUE, serializer = nothing) -> value

A value from its JSON for one field (DRF's `Field.run_validation`): missing, null and blank values, then the
conversion, then the field's validators and limits. Throws `InvalidValue` with the errors, or `SkipFieldValue` when the
field is to be left out (no value and no default).
"""
function run_validation(f::SerializerField, data = NO_VALUE, b = nothing)
    f.read_only && return field_default(f, b)
    if data === NO_VALUE
        bound_partial(b) && throw(SkipFieldValue())
        f.required && field_fail(f, "required")
        return field_default(f, b)
    end
    k = f.kind
    k === :decimal && f.allow_null && data isa AbstractString && isempty(strip(data)) && return nothing
    if data === nothing
        f.allow_null || field_fail(f, "null")
        f.source == "*" || return nothing
    end
    if (k in CHAR_KINDS || (k === :model && model_field_kind(f) === :char)) && data isa AbstractString &&
       (isempty(data) || (get(f.opts, :trim_whitespace, true) && isempty(strip(data))))
        get(f.opts, :allow_blank, false) || field_fail(f, "blank")
        return ""
    end
    v = to_internal_value(f, data, b)
    run_field_validators(f, v)
    v
end

"The field's validators and limits on a converted value; all of their messages at once (DRF's run_validators)."
function run_field_validators(f::SerializerField, v)
    errs = Any[]
    isempty(f.validators) || for m in Juango.validator_errors(f, v)
        push!(errs, String(m))
    end
    o = f.opts
    if (f.kind in CHAR_KINDS || (f.kind === :model && model_field_kind(f) === :char)) && v isa AbstractString
        n = length(v)
        (mx = get(o, :max_length, nothing)) !== nothing && n > mx && push!(errs, field_msg(f, "max_length"; max_length = mx))
        (mn = get(o, :min_length, nothing)) !== nothing && n < mn && push!(errs, field_msg(f, "min_length"; min_length = mn))
        occursin('\0', v) && push!(errs, field_msg(f, "null_characters_not_allowed"))
        for c in v
            0xD800 <= UInt32(c) <= 0xDFFF || continue
            push!(errs, field_msg(f, "surrogate_characters_not_allowed"; code_point = uppercase(string(UInt32(c), base = 16, pad = 4))))
            break
        end
    end
    if v isa Union{Real,Dates.Period,Dates.CompoundPeriod} && !(v isa Bool)
        mx, mn = get(o, :max_value, nothing), get(o, :min_value, nothing)
        lim(x) = f.kind === :duration ? Juango.duration_us(x) : x
        shown(x) = f.kind === :duration ? Juango.duration_string(x) : x isa AbstractFloat && isinteger(x) && f.kind !== :float ? Int(x) : x
        mx !== nothing && lim(v) > lim(mx) && push!(errs, field_msg(f, "max_value"; max_value = shown(mx)))
        mn !== nothing && lim(v) < lim(mn) && push!(errs, field_msg(f, "min_value"; min_value = shown(mn)))
    end
    isempty(errs) || throw(InvalidValue(errs))
    nothing
end

"A JSON value as Python's `str()` would write it (what DRF's number fields parse)."
pystr_value(x::Bool) = x ? "True" : "False"
pystr_value(x::AbstractFloat) = isinteger(x) && abs(x) < 1e16 ? string(Int(x)) * ".0" : string(x)
pystr_value(x) = string(x)

"""
    to_internal_value(field, data, serializer = nothing) -> value

The conversion of one field's (not null) JSON value (DRF's `Field.to_internal_value`); throws `InvalidValue`.
"""
function to_internal_value(f::SerializerField, data, b = nothing)
    k, o = f.kind, f.opts
    if k === :bool
        x = data isa AbstractString ? lowercase(data) : data
        x isa Union{AbstractString,Number} || field_fail(f, "invalid")
        (x in ("t", "y", "yes", "true", "on", "1") || (x isa Number && x == 1)) && return true
        (x in ("f", "n", "no", "false", "off", "0") || (x isa Number && x == 0)) && return false
        f.allow_null && x in ("null", "") && return nothing
        field_fail(f, "invalid")
    elseif k in CHAR_KINDS
        (data isa Bool || !(data isa Union{AbstractString,Real})) && field_fail(f, "invalid")
        if k === :ip
            data isa AbstractString || field_fail(f, "invalid")
            occursin(":::", data) && field_fail(f, "invalid")
            if occursin(':', data) && o[:protocol] in ("both", "ipv6")
                r = Juango.clean_ip(data, "ipv6", o[:protocol] == "both")
                r isa Tuple && field_fail(f, "invalid")
                return r
            end
            r = Juango.clean_ip(strip(data), o[:protocol])
            r isa Tuple && throw(InvalidValue(Any[o[:protocol] == "ipv4" ? "Enter a valid IPv4 address." : field_msg(f, "invalid")]))
            return r
        end
        s = data isa AbstractString ? String(data) : pystr_value(data)
        return get(o, :trim_whitespace, true) ? String(strip(s)) : s
    elseif k === :uuid
        data isa UUID && return data
        if data isa Integer && !(data isa Bool)
            0 <= data <= typemax(UInt128) || field_fail(f, "invalid")
            return UUID(UInt128(data))
        end
        data isa AbstractString || field_fail(f, "invalid")
        h = replace(lowercase(strip(data)), "urn:" => "", "uuid:" => "", "{" => "", "}" => "", "-" => "")
        (length(h) == 32 && all(c -> c in '0':'9' || c in 'a':'f', h)) || field_fail(f, "invalid")
        return UUID(parse(UInt128, h; base = 16))
    elseif k in (:int, :bigint)
        data isa AbstractString && length(data) > 1000 && field_fail(f, "max_string_length")
        s = replace(strip(data isa AbstractString ? data : pystr_value(data)), r"\.0*\s*$" => "")
        v = tryparse(Int, s)
        v === nothing && (v = tryparse(BigInt, s))
        v === nothing && field_fail(f, "invalid")
        return v
    elseif k === :float
        data isa AbstractString && length(data) > 1000 && field_fail(f, "max_string_length")
        v = data isa Bool ? Float64(data) : data isa Integer ? Float64(data) : data isa Real ? Float64(data) :
            data isa AbstractString ? tryparse(Float64, strip(data)) : nothing
        v === nothing && field_fail(f, "invalid")
        data isa Integer && !isfinite(v) && field_fail(f, "overflow")
        isfinite(v) || field_fail(f, "invalid")
        return v
    elseif k === :decimal
        data isa Union{AbstractDict,AbstractVector,Bool} && field_fail(f, "invalid")
        v = data isa Decimal ? data : data isa AbstractFloat ? (isfinite(data) ? Decimal(data) : nothing) :
            (s = strip(data isa AbstractString ? data : string(data)); length(s) > 1000 && field_fail(f, "max_string_length"); tryparse(Decimal, s))
        v === nothing && field_fail(f, "invalid")
        return quantize_decimal(f, decimal_precision(f, v))
    elseif k in (:date, :datetime, :time)
        return temporal_internal(f, data)
    elseif k === :duration
        data isa Union{Dates.Period,Dates.CompoundPeriod} && return data
        data isa Union{AbstractDict,AbstractVector,Bool} && field_fail(f, "invalid"; format = "[DD] [HH:[MM:]]ss[.uuuuuu]")
        s = strip(data isa AbstractString ? data : pystr_value(data))
        m = match(r"^(-?\d+) ", s)
        m !== nothing && abs(parse(BigInt, m[1])) > 999_999_999 && field_fail(f, "overflow"; min_days = -999999999, max_days = 999999999)
        v = Juango.parse_duration(s)
        v === nothing && field_fail(f, "invalid"; format = "[DD] [HH:[MM:]]ss[.uuuuuu]")
        return v
    elseif k in (:choice, :filepath)
        return choice_value(f, data)
    elseif k === :multichoice
        (data isa AbstractString || !(data isa Union{AbstractVector,Tuple,AbstractSet})) && field_fail(f, "not_a_list"; input_type = json_type_name(data))
        isempty(data) && !get(o, :allow_empty, true) && field_fail(f, "empty")
        return unique!(Any[choice_value(f, x) for x in data])
    elseif k in (:file, :image)
        return file_internal(f, data)
    elseif k === :list
        data isa QueryDict && (data = collect(values(data)))
        (data isa AbstractString || !(data isa Union{AbstractVector,Tuple})) && field_fail(f, "not_a_list"; input_type = json_type_name(data))
        isempty(data) && !get(o, :allow_empty, true) && field_fail(f, "empty")
        (mn = get(o, :min_length, nothing)) !== nothing && length(data) < mn && field_fail(f, "min_length"; min_length = mn)
        (mx = get(o, :max_length, nothing)) !== nothing && length(data) > mx && field_fail(f, "max_length"; max_length = mx)
        c = o[:child]
        c === nothing && return collect(Any, data)
        out = Any[]; errs = Dict{Int,Any}()
        for (i, x) in enumerate(data)
            try
                push!(out, run_validation(c, x, b))
            catch e
                e isa InvalidValue || rethrow()
                errs[i - 1] = e.detail
            end
        end
        isempty(errs) || throw(InvalidValue(errs))
        return out
    elseif k in (:dict, :hstore)
        data isa AbstractDict || field_fail(f, "not_a_dict"; input_type = json_type_name(data))
        isempty(data) && !get(o, :allow_empty, true) && field_fail(f, "empty")
        c = o[:child]
        out = Dict{String,Any}(); errs = Dict{String,Any}()
        for (kk, x) in data
            try
                out[string(kk)] = c === nothing ? x : run_validation(c, x, b)
            catch e
                e isa InvalidValue || rethrow()
                errs[string(kk)] = e.detail
            end
        end
        isempty(errs) || throw(InvalidValue(errs))
        return out
    elseif k === :json
        if get(o, :binary, false) || (b !== nothing && getfield(b, :initial) isa QueryDict)
            data isa AbstractString || return data
            return try JSON.parse(data) catch; field_fail(f, "invalid") end
        end
        json_safe(data) || field_fail(f, "invalid")
        return data
    elseif k === :hidden || k === :readonly
        return data
    elseif k === :custom
        g = get(o, :to_internal_value, nothing)
        g === nothing && throw(ArgumentError("serializers.Field: give `to_internal_value = data -> value` to make it writable"))
        return call_with_serializer(g, b, data)
    elseif k in (:pk_related, :slug_related, :hyperlinked_related)
        return related_internal(f, data, b)
    elseif k === :nested
        return nested_internal(f, data, b)
    elseif k === :model
        mf = o[:model_field]
        v, e = decode_field_value(mf, data)
        e === nothing || throw(InvalidValue(Any[get(f.error_messages, "invalid", e)]))
        return v isa AbstractString && mf.kind in STRING_KINDS && get(o, :trim_whitespace, true) ? String(strip(v)) : v
    end
    data
end

"""
A model field as a serializer field (DRF's ModelSerializer.build_field), with `extra_kwargs`' options: required unless the
model can do without it, null and blank as the model allows, text trimmed and limited to the model's max_length.
"""
function build_model_field(mf, ex::AbstractDict)
    text = mf isa Field && mf.kind in STRING_KINDS
    base = mf isa Field ? ser_required(mf) : false
    req = get(ex, :required, base && !haskey(ex, :default))
    make_field(:model; required = req, allow_null = get(ex, :allow_null, mf isa Field ? mf.null : false),
               default = get(ex, :default, NO_VALUE), validators = get(ex, :validators, Any[]), error_messages = get(ex, :error_messages, nothing),
               label = get(ex, :label, nothing), help_text = get(ex, :help_text, nothing),
               model_field = mf, allow_blank = get(ex, :allow_blank, mf isa Field ? mf.blank : true), trim_whitespace = get(ex, :trim_whitespace, true),
               max_length = get(ex, :max_length, text ? mf.max_length : nothing), min_length = get(ex, :min_length, nothing),
               max_value = get(ex, :max_value, nothing), min_value = get(ex, :min_value, nothing),
               # (extra_kwargs' validators replace the model field's, as DRF's: the model field is checked without its own)
               model_field_unvalidated = mf isa Field && haskey(ex, :validators) ? unvalidated_field(mf) : nothing)
end
"A copy of a model field without its validators, for extra_kwargs' validators to replace them."
unvalidated_field(mf::Field) = (g = deepcopy(mf); empty!(g.validators); g)
"The kind of serializer field a model field is, for its messages: text, integer, number, decimal, a relation..."
function model_field_kind(f::SerializerField)
    mf = f.opts[:model_field]
    mf isa Field || return :base
    k = mf.kind
    k in STRING_KINDS ? :char : k in INT_KINDS ? :int : k === :float ? :float : k === :decimal ? :decimal : k in (:fk, :o2o) ? :pk_related :
        k in (:file, :image) ? k : k in (:date, :datetime, :time, :duration, :bool, :uuid, :json) ? k : :base
end

"Whether a value can be written as JSON: no infinities, NaNs, sets or other things JSON has no form for."
json_safe(x::Union{Nothing,Bool,AbstractString,Integer}) = true
json_safe(x::AbstractFloat) = isfinite(x)
json_safe(x::Decimal) = true
json_safe(x::Union{AbstractVector,Tuple}) = all(json_safe, x)
json_safe(x::AbstractDict) = all(p -> p.first isa Union{AbstractString,Symbol,Integer} && json_safe(p.second), x)
json_safe(x) = false

"A choice by its value or the value's text (DRF matches `str(data)`), else invalid_choice."
function choice_value(f::SerializerField, data)
    data == "" && get(f.opts, :allow_blank, false) && return ""
    s = data isa Bool ? pystr_value(data) : string(data)
    for (v, _) in f.opts[:choice_pairs]
        (v == data && typeof(v) == typeof(data)) && return v
    end
    for (v, _) in f.opts[:choice_pairs]
        (v isa Bool ? pystr_value(v) : string(v)) == s && return v
    end
    field_fail(f, "invalid_choice"; input = data)
end

"DRF's DecimalField.validate_precision: max_digits, decimal_places and the whole digits they leave."
function decimal_precision(f::SerializerField, v::Decimal)
    n = iszero(v.c) ? 1 : ndigits(v.c)
    total, whole, places = v.q >= 0 ? (n + (iszero(v.c) ? 0 : v.q), n + (iszero(v.c) ? 0 : v.q), 0) :
                           n > -v.q ? (n, n + v.q, -v.q) : (-v.q, 0, -v.q)
    md, dp = get(f.opts, :max_digits, nothing), get(f.opts, :decimal_places, nothing)
    md !== nothing && total > md && field_fail(f, "max_digits"; max_digits = md)
    dp !== nothing && places > dp && field_fail(f, "max_decimal_places"; max_decimal_places = dp)
    md !== nothing && dp !== nothing && whole > md - dp && field_fail(f, "max_whole_digits"; max_whole_digits = md - dp)
    v
end
quantize_decimal(f::SerializerField, v::Decimal) = (dp = get(f.opts, :decimal_places, nothing); dp === nothing ? v : round(v; digits = dp))

# (model fields standing in for a temporal field's parsing and showing: see decode_temporal and field_representation)
const TEMPORAL_MODEL_FIELDS = Dict{Symbol,Any}()
temporal_model_field(k::Symbol) = get!(() -> k === :date ? Juango.DateField() : k === :time ? Juango.TimeField() : Juango.DateTimeField(),
                                       TEMPORAL_MODEL_FIELDS, k)

function temporal_internal(f::SerializerField, data)
    k = f.kind
    if k === :date
        data isa DateTime && field_fail(f, "datetime")
        data isa Date && return data
    elseif k === :datetime
        data isa Date && field_fail(f, "date")
        data isa Union{DateTime,Juango.TimeZones.ZonedDateTime} && return data
    else
        data isa Dates.Time && return data
    end
    fmts = get(f.opts, :input_formats, nothing)
    data isa AbstractString || field_fail(f, "invalid"; format = temporal_human(k, something(fmts, api_setting(TEMPORAL_INPUT_SETTING[k]))))
    v, e = decode_temporal(temporal_model_field(k), data, fmts === nothing ? api_setting(TEMPORAL_INPUT_SETTING[k]) : fmts)
    e === nothing || throw(InvalidValue(Any[haskey(f.error_messages, "invalid") ?
                                            field_msg(f, "invalid"; format = temporal_human(k, something(fmts, api_setting(TEMPORAL_INPUT_SETTING[k])))) : e]))
    v
end
temporal_human(k, fmts) = join([is_iso(fm) ? ISO_HUMAN[k] : string(fm) for fm in fmts], ", ")

function file_internal(f::SerializerField, x)
    x isa UploadedFile || field_fail(f, "invalid")
    isempty(x.name) && field_fail(f, "no_name")
    mx = get(f.opts, :max_length, nothing)
    mx !== nothing && length(x.name) > mx && field_fail(f, "max_length"; max_length = mx, length = length(x.name))
    size(x) == 0 && !get(f.opts, :allow_empty_file, false) && field_fail(f, "empty")
    f.kind === :image && Juango.image_size(read(x)) === nothing && field_fail(f, "invalid_image")
    x
end

"The rows a related field may be written with: its `queryset` (a function takes the request)."
function field_queryset(f::SerializerField, b)
    q = f.opts[:queryset]
    q isa QuerySet ? q : q(get(bound_context(b), :request, nothing))
end
function related_internal(f::SerializerField, data, b)
    if get(f.opts, :many, false)
        (data isa AbstractString || !(data isa Union{AbstractVector,Tuple})) &&
            throw(InvalidValue(Any[ErrorDetail(format_message(get(f.error_messages, "not_a_list", FIELD_MESSAGES[:many]["not_a_list"]), (input_type = json_type_name(data),)), "not_a_list")]))
        isempty(data) && !get(f.opts, :allow_empty, true) &&
            throw(InvalidValue(Any[get(f.error_messages, "empty", FIELD_MESSAGES[:many]["empty"])]))
        return Any[related_one(f, x, b) for x in data]
    end
    related_one(f, data, b)
end
function related_one(f::SerializerField, x, b)
    f.kind === :hyperlinked_related && return hyperlinked_object(f, x, b)
    qs = field_queryset(f, b)
    R = model_of(qs)
    if f.kind === :pk_related
        x isa Union{AbstractDict,AbstractVector,Bool} && field_fail(f, "incorrect_type"; data_type = json_type_name(x))
        v = pk_kind(R) === :uuid ? (x isa AbstractString ? tryparse(UUID, x) : nothing) : natural_pk(R) ? x :
            x isa Integer ? Int(x) : x isa AbstractFloat && isinteger(x) ? Int(x) : x isa AbstractString ? tryparse(Int, strip(x)) : nothing
        o = v === nothing ? nothing : first(filter(qs, Q(:pk => v)))
        o === nothing && field_fail(f, "does_not_exist"; pk_value = x)
        return o
    end
    x isa Union{AbstractDict,AbstractVector} && field_fail(f, "invalid")
    sf = Symbol(f.opts[:slug_field])
    o = first(filter(qs, Q(sf => x)))
    o === nothing && field_fail(f, "does_not_exist"; slug_name = sf, value = x)
    o
end

"""
Call a hook with the serializer as an extra last argument when it takes one: `f(args..., serializer)`, else
`f(args...)`.
"""
call_with_serializer(g, b, args...) = b !== nothing && applicable(g, args..., b) ? g(args..., b) : g(args...)

# --- hyperlinks (DRF's HyperlinkedRelatedField and HyperlinkedIdentityField) ----------------------------------------

"""
An object's URL (DRF's HyperlinkedRelatedField.get_url): its `view_name` reversed with its `lookup_field` as the URL's
`lookup_url_kwarg`, absolute with the context's request, in the request's version, with the context's format suffix.
`nothing` for an object not saved yet.
"""
function hyperlink(f::SerializerField, @nospecialize(obj), ctx)
    obj === nothing && return nothing
    obj isa Model || return to_api_json(obj)
    obj.pk === nothing && return nothing
    o = f.opts
    lf = o[:lookup_field]
    val = lf == "pk" ? obj.pk : getproperty(obj, Symbol(lf))
    val === nothing && return nothing
    kw = Dict{Symbol,Any}(Symbol(o[:lookup_url_kwarg]) => to_api_json(val))
    fmt = something(get(o, :format, nothing), get(ctx, :format, nothing), Some(nothing))
    try
        api_reverse(o[:view_name], get(ctx, :request, nothing); format = fmt, kw...)
    catch e
        e isa Juango.NoReverseMatch || rethrow()
        throw(Juango.ImproperlyConfigured("Could not resolve URL for hyperlinked relationship using view name \"$(o[:view_name])\". You may " *
                                          "have failed to include the related model in your API, or incorrectly configured the `lookup_field` " *
                                          "attribute on this field."))
    end
end
"""
The object a hyperlink names (DRF's HyperlinkedRelatedField.to_internal_value): its path resolved (an absolute URL's
too), the URL's name checked against `view_name` (in the request's version's namespace), and the object found in the
field's queryset by `lookup_field`.
"""
function hyperlinked_object(f::SerializerField, x, b)
    x isa AbstractString || field_fail(f, "incorrect_type"; data_type = json_type_name(x))
    p = String(x)
    if (m = match(r"^[A-Za-z][A-Za-z0-9+.-]*://[^/]*(/[^?#]*)?", p)) !== nothing
        p = m[1] === nothing ? "/" : String(m[1])
    else
        p = String(first(split(p, r"[?#]")))
    end
    sp = Juango.get_script_prefix()
    startswith(p, sp) && (p = "/" * p[ncodeunits(sp)+1:end])
    p = Juango.percent_decode(p)
    rm = try
        Juango.resolve(p)
    catch e
        e isa Union{Http404,ArgumentError} || rethrow()
        nothing
    end
    rm === nothing && field_fail(f, "no_match")
    req = get(bound_context(b), :request, nothing)
    expected = String(f.opts[:view_name])
    if req !== nothing
        scheme = get(req.meta, :api_versioning, nothing)
        v = api_version(req)
        v === nothing || (expected = versioned_viewname(scheme, expected, v))
    end
    rm.view_name == expected || field_fail(f, "incorrect_match")
    raw = get(rm.kwargs, Symbol(f.opts[:lookup_url_kwarg]), nothing)
    qs = field_queryset(f, b)
    lf = Symbol(f.opts[:lookup_field])
    o = raw === nothing ? nothing : try
        first(filter(qs, Q((lf === :pk ? :pk : lf) => (lf === :pk ? pk_value(model_of(qs), raw) : raw))))
    catch e
        e isa Union{ArgumentError,MethodError,InexactError} || rethrow()
        nothing
    end
    o === nothing && field_fail(f, "does_not_exist")
    o
end

# --- showing one field --------------------------------------------------------------------------------------------

"""
    to_representation(field, value, context = Dict()) -> JSON value

One field's (not null) value as the serializer shows it (DRF's `Field.to_representation`).
"""
function to_representation(f::SerializerField, v, ctx = Dict{Symbol,Any}())
    k, o = f.kind, f.opts
    if k === :bool
        x = v isa AbstractString ? lowercase(v) : v
        x in ("t", "y", "yes", "true", "on", "1") && return true
        x in ("f", "n", "no", "false", "off", "0") && return false
        f.allow_null && (x === nothing || x in ("null", "")) && return nothing
        x isa Number && return !iszero(x)
        x isa Union{AbstractVector,AbstractDict,AbstractSet,Tuple,AbstractString} && return !isempty(x)
        return x === nothing ? false : true
    elseif k in CHAR_KINDS
        return v isa AbstractString ? String(v) : pystr_value(v)
    elseif k === :uuid
        fmt = o[:format]
        u = v isa UUID ? v : UUID(string(v))
        return fmt == "hex_verbose" ? string(u) : fmt == "hex" ? replace(string(u), "-" => "") : fmt == "urn" ? "urn:uuid:" * string(u) :
               Integer(UInt128(u))
    elseif k in (:int, :bigint)
        if k === :bigint && something(get(o, :coerce_to_string, nothing), api_setting(:COERCE_BIGINT_TO_STRING))
            return v === nothing ? "" : string(v isa AbstractString ? parse(BigInt, v) : v isa AbstractFloat ? Int(v) : v)
        end
        return v isa AbstractString ? (x = tryparse(Int, v); x === nothing ? parse(BigInt, v) : x) : v isa AbstractFloat ? Int(v) : v
    elseif k === :float
        return v isa AbstractString ? parse(Float64, v) : Float64(v)
    elseif k === :decimal
        coerce = something(get(o, :coerce_to_string, nothing), api_setting(:COERCE_DECIMAL_TO_STRING))
        v === nothing && return coerce ? "" : nothing
        d = v isa Decimal ? v : v isa AbstractFloat ? Decimal(v) : parse(Decimal, strip(string(v)))
        q = quantize_decimal(f, d)
        get(o, :normalize_output, false) && (q = normalize_decimal(q))
        coerce || return Float64(q)
        dp = get(o, :decimal_places, nothing)
        return dp === nothing || get(o, :normalize_output, false) ? string(q) : decimal_string(q, dp)
    elseif k in (:date, :datetime, :time)
        (v === nothing || v == "") && return nothing
        v isa AbstractString && return v
        fmt = get(o, :format, NO_VALUE)
        fmt === nothing && return v
        fmt === NO_VALUE && return field_representation(temporal_model_field(k), v)
        is_iso(fmt) && return k === :date ? string(v) : k === :time ? value_to_json(temporal_model_field(k), v) : Juango.serial_datetime(Juango.localtime(v))
        return Dates.format(v isa Juango.TimeZones.ZonedDateTime ? DateTime(Juango.localtime(v)) : v, as_dateformat(fmt))
    elseif k === :duration
        fmt = get(o, :format, NO_VALUE)
        fmt === NO_VALUE && (fmt = api_setting(:DURATION_FORMAT); check_duration_format(fmt))
        fmt === nothing && return v
        return lowercase(fmt) == "iso-8601" ? Juango.duration_iso_string(v) : Juango.duration_string(v; serial = true)
    elseif k in (:choice, :filepath)
        (v === nothing || v == "") && return v
        s = v isa Bool ? pystr_value(v) : string(v)
        for (c, _) in o[:choice_pairs]
            (c isa Bool ? pystr_value(c) : string(c)) == s && return to_api_json(c)
        end
        return to_api_json(v)
    elseif k === :multichoice
        return unique!(Any[to_representation_choice(f, x) for x in v])
    elseif k in (:file, :image)
        v isa UploadedFile && return v.name
        (v === nothing || isempty(v.name)) && return nothing
        something(get(o, :use_url, nothing), api_setting(:UPLOADED_FILES_USE_URL)) || return v.name
        req = get(ctx, :request, nothing)
        return req === nothing ? v.url : build_absolute_uri(req, v.url)
    elseif k === :list
        c = o[:child]
        return Any[x === nothing ? nothing : c === nothing ? to_api_json(x) : to_representation(c, x, ctx) for x in v]
    elseif k in (:dict, :hstore)
        c = o[:child]
        return Dict{String,Any}(string(kk) => (x === nothing ? nothing : c === nothing ? to_api_json(x) : to_representation(c, x, ctx)) for (kk, x) in v)
    elseif k === :json
        return get(o, :binary, false) ? JSON.json(v) : v
    elseif k === :method
        g = o[:method]
        g === nothing && throw(ArgumentError("SerializerMethodField without a method: give `get_<field> = obj -> ...` to the serializer"))
        return to_api_json(call_computed(g, v, ctx))
    elseif k === :custom
        g = get(o, :to_representation, nothing)
        return g === nothing ? to_api_json(v) : to_api_json(g(v))
    elseif k in (:pk_related, :slug_related, :string_related)
        one(x) = x === nothing ? nothing : k === :pk_related ? to_api_json(x isa Model ? x.pk : x) :
                 k === :slug_related ? to_api_json(getproperty(x, Symbol(o[:slug_field]))) : string(x)
        get(o, :many, false) || return one(v)
        return Any[one(x) for x in items_of(v)]
    elseif k in (:hyperlinked_related, :hyperlinked_identity)
        get(o, :many, false) || return hyperlink(f, v, ctx)
        return Any[hyperlink(f, x, ctx) for x in items_of(v)]
    elseif k === :nested
        s = o[:serializer]
        get(o, :many, false) || return to_representation(s, v, ctx)
        return Any[to_representation(s, x, ctx) for x in items_of(v)]
    end
    if k === :model                                     # (a model field's, by extra_kwargs' source: shown as the model shows it)
        mf = o[:model_field]
        return mf isa Field ? field_representation(mf, v) : to_api_json(v)
    end
    to_api_json(v)
end
"A list's items: a vector as it is, a queryset or a relation fetched."
items_of(v) = v isa Union{AbstractVector,Tuple,AbstractSet} ? v : collect(fetch(v))
to_representation_choice(f, x) = (s = string(x); for (c, _) in f.opts[:choice_pairs]; string(c) == s && return to_api_json(c); end; to_api_json(x))
"A decimal without trailing zeros after the point (Python's Decimal.normalize)."
function normalize_decimal(d::Decimal)
    c, q = d.c, d.q
    iszero(c) && return Decimal(0)
    while q < 0 && iszero(rem(c, 10))
        c = div(c, 10); q += 1
    end
    Decimal(c, q, Val(:raw))
end

"The value a field shows when nothing is bound (DRF's `initial`): '' for text, false for a boolean, [] for lists."
function field_initial(f::SerializerField)
    f.initial === NO_VALUE || return f.initial isa Function ? f.initial() : f.initial
    k = f.kind
    k in CHAR_KINDS && return ""
    k === :bool && return f.allow_null ? nothing : false
    k in (:list, :multichoice) && return Any[]
    k in (:dict, :hstore) && return Dict{String,Any}()
    k === :nested && !get(f.opts, :many, false) && (s = f.opts[:serializer]; s isa Serializer) && return serializer_initial(s)
    k === :nested && return Any[]
    nothing
end

# --- the plain Serializer -----------------------------------------------------------------------------------------

const SERIALIZER_HOOKS = (:validate, :create, :update, :to_representation, :to_internal_value, :validators, :list_create, :list_update)

"""
    Serializer(; field = serializers.CharField(...), ..., validate_field = v -> v, get_field = obj -> ...,
                 validate = (attrs, instance) -> nothing, create = attrs -> obj, update = (instance, attrs) -> obj,
                 to_representation = (data, obj) -> data, to_internal_value = (attrs, data) -> attrs, validators = [...])
    Serializer(Parent, ...; more...)

DRF's Serializer: declared fields (keyword arguments whose values are fields of `serializers`, or serializers to nest:
`plate = PlateSerializer`, `wells = WellSerializer(many = true, read_only = true)`) and hooks, by name as DRF's methods:

- `validate_<field> = value -> value` (or `(value, serializer) -> value`): a field's own check, after its type's; return
  the value to keep (as DRF's), or throw `ValidationError` for its errors.
- `get_<field> = obj -> value` (or `(obj, request) -> value`): a `serializers.SerializerMethodField()`'s value.
- `validate = (attrs, instance) -> nothing`: checks across fields, after each field's. Throw `ValidationError`
  (`ValidationError("...")` for non_field_errors, `ValidationError(Dict(:field => ["..."]))` for a field's) or return a Dict
  of errors; change `attrs` in place to change the validated data.
- `validators = [attrs -> ...]`: the serializer's validators (DRF's Meta.validators), before `validate`.
- `create = attrs -> obj` and `update = (instance, attrs) -> obj`: what `save!(ser; extra...)` does (with the extras in
  `attrs`); without them saving is an error, as DRF's. `list_create`/`list_update` replace saving with `many = true`
  (`list_update = (instances, attrs_list) -> objs`; DRF's ListSerializer refuses bulk updates without one).
- `to_representation = (data, obj) -> data` and `to_internal_value = (attrs, data) -> attrs`: change the shown data
  or the validated data after the fields' (DRF's overrides that call `super()` first).

Each hook may take the bound serializer as a last argument (for `.context`, `.instance`, `.initial`). Parent serializers
come first and their fields and hooks are inherited (the first parent's win); `field = nothing` drops an inherited
field. Bind it as a ModelSerializer: `S(obj)`, `S(data = d)`, `S(obj; data = d, partial = true)`, `S(objs; many = true)`,
with `context = Dict(...)` and `request`.
"""
struct Serializer <: BaseSerializer
    fields::Vector{Pair{Symbol,SerializerField}}
    hooks::Dict{Symbol,Any}
end
function Serializer(parents::Serializer...; kw...)
    fields = Pair{Symbol,SerializerField}[]
    hooks = Dict{Symbol,Any}()
    for p in parents
        for (n, f) in p.fields
            any(x -> x.first === n, fields) || push!(fields, n => f)
        end
        for (k, v) in p.hooks
            k === :component_name && continue                       # (a name of its own: the parent's isn't inherited)
            haskey(hooks, k) || (hooks[k] = v)
        end
    end
    for (k, v) in pairs(kw)
        i = findfirst(x -> x.first === k, fields)
        if v === nothing
            i === nothing || deleteat!(fields, i)
            delete!(hooks, k)
            continue
        end
        d = as_declared(v)
        if d !== nothing
            i === nothing ? push!(fields, k => d) : (fields[i] = k => d)
        elseif k in SERIALIZER_HOOKS || startswith(string(k), "validate_") || startswith(string(k), "get_")
            hooks[k] = v
        elseif k === :component_name
            hooks[k] = string(v)
        else
            throw(ArgumentError("Serializer: $k = $(repr(v)) is neither a field (serializers.CharField(...) and the others, or a serializer " *
                                "to nest) nor a hook ($(join(SERIALIZER_HOOKS, ", ")), validate_<field>, get_<field>)"))
        end
    end
    # (a SerializerMethodField's method: its own, else the serializer's get_<field>)
    for (i, (n, f)) in enumerate(fields)
        f.kind === :method && get(f.opts, :method, nothing) === nothing || continue
        g = get(hooks, Symbol("get_", n), nothing)
        g === nothing && continue
        f2 = deepcopy_field(f); f2.opts[:method] = g
        fields[i] = n => f2
    end
    Serializer(fields, hooks)
end
"A narrower copy of a serializer: only the fields named (DRF's dynamic fields)."
narrowed(s::Serializer, keep) = (k = Set{Symbol}(Symbol.(keep)); Serializer(filter(p -> p.first in k, s.fields), s.hooks))
deepcopy_field(f::SerializerField) = SerializerField(f.kind, f.read_only, f.write_only, f.required, f.default, f.initial, f.source, f.label,
                                                     f.help_text, f.allow_null, copy(f.validators), copy(f.error_messages), copy(f.opts))
Base.show(io::IO, s::Serializer) = print(io, "Serializer(", join(string.(first.(s.fields)), ", "), ")")

"The serializer's fields by name (DRF's `.fields`)."
serializer_fields(s::Serializer) = Dict{Symbol,SerializerField}(s.fields)

"A nested serializer as a field: `S(many = true, read_only = true)` and the like (DRF's nesting by instance)."
function nested_declaration(s::BaseSerializer, many::Bool; kw...)
    lk = (:allow_empty, :max_length, :min_length)
    make_field(:nested; serializer = s, many = many, (k => v for (k, v) in pairs(kw) if k in lk)...,
               (k => v for (k, v) in pairs(kw) if !(k in lk))...)
end

"A key of the data: by its name (a String), or as a Symbol."
function input_value(data, key::String)
    haskey(data, key) && return data[key]
    data isa QueryDict && return NO_VALUE
    k = Symbol(key)
    data isa AbstractDict && haskey(data, k) ? data[k] : NO_VALUE
end

"A field's input from the data (DRF's get_value): missing is `NO_VALUE`; a form's empty and missing inputs as DRF reads them."
function field_input(f::SerializerField, n::Symbol, data, b)
    f.kind === :hidden && return NO_VALUE
    key = string(n)
    if data isa QueryDict
        if f.kind in (:list, :multichoice) || (f.kind in (:pk_related, :slug_related, :hyperlinked_related) && get(f.opts, :many, false))
            haskey(data, key) || return bound_partial(b) ? NO_VALUE : (f.kind === :list ? NO_VALUE : Any[])
            return collect(Any, getlist(data, key))
        end
        if !haskey(data, key)
            bound_partial(b) && return NO_VALUE
            return f.kind === :bool ? (f.allow_null ? nothing : (f.default === NO_VALUE ? false : field_default(f, b))) : NO_VALUE
        end
        r = data[key]
        r == "" && f.allow_null && return get(f.opts, :allow_blank, false) ? "" : nothing
        r == "" && !f.required && return get(f.opts, :allow_blank, false) ? "" : NO_VALUE
        return r
    end
    input_value(data, key)
end

"Put a validated value where its source says: `attrs[name]`, `attrs[a][b]` for `a.b`, or merged in for `*`."
function set_source!(attrs::AbstractDict, f::SerializerField, n::Symbol, v)
    src = f.source
    if src == "*"
        v isa AbstractDict && for (k, x) in v
            attrs[Symbol(k)] = x
        end
        return attrs
    end
    parts = src === nothing ? [n] : Symbol.(split(src, '.'))
    d = attrs
    for p in parts[1:end-1]
        d = get!(() -> Dict{Symbol,Any}(), d, p)
    end
    d[parts[end]] = v
    attrs
end

"An attribute or key of an object (DRF's get_attribute): `(true, value)`, or `(false, nothing)` when it has none."
function lookup_attr(@nospecialize(o), name::Symbol)
    o === nothing && return (false, nothing)
    if o isa AbstractDict
        haskey(o, string(name)) && return (true, o[string(name)])
        haskey(o, name) && return (true, o[name])
        return (false, nothing)
    end
    hasproperty(o, name) || return (false, nothing)
    v = getproperty(o, name)
    (true, v isa Function && applicable(v) ? v() : v)
end

struct MissingAttribute <: Exception
    msg::String
end
Base.showerror(io::IO, e::MissingAttribute) = print(io, "MissingAttribute: ", e.msg)

"The value of a field on an outgoing object, by its source (DRF's Field.get_attribute)."
function field_attribute(f::SerializerField, n::Symbol, @nospecialize(o), sname = "Serializer")
    f.source == "*" && return o
    parts = f.source === nothing ? [n] : Symbol.(split(f.source, '.'))
    x = o
    for p in parts
        found, x = lookup_attr(x, p)
        if !found
            f.default !== NO_VALUE && return ser_default_value(f.default, f, nothing)
            f.allow_null && return nothing
            f.required || throw(SkipFieldValue())
            throw(MissingAttribute("Got an error when attempting to get a value for field `$n` on serializer `$sname`.\n" *
                                   "The serializer field might be named incorrectly and not match any attribute or key on the `$(nameof(typeof(o)))` instance.\n" *
                                   "Original exception text was: no `$p`."))
        end
    end
    x
end

"An object as a plain serializer shows it (DRF's Serializer.to_representation)."
function to_representation(s::Serializer, @nospecialize(o), ctx = Dict{Symbol,Any}())
    d = Dict{String,Any}()
    for (n, f) in s.fields
        f.write_only && continue
        v = try
            field_attribute(f, n, o)
        catch e
            e isa SkipFieldValue && continue
            rethrow()
        end
        d[string(n)] = v === nothing ? nothing : to_representation(f, v, ctx)
    end
    h = get(s.hooks, :to_representation, nothing)
    h === nothing ? d : h(d, o)
end
serializer_initial(s::Serializer) = Dict{String,Any}(string(n) => field_initial(f) for (n, f) in s.fields if !f.write_only)

"A Juango `ValidationError`'s messages as one field's errors (all of them), or as a serializer's (by field)."
validation_messages(e::ValidationError) =
    Any[ErrorDetail(Juango.error_text(d), something(d.code, e.code, "invalid")) for k in sort!(collect(keys(e.details))) for d in e.details[k]]
function serializer_error_dict(e)
    e isa InvalidValue && return e.detail isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in e.detail) :
                                 Dict{String,Any}(non_field_key() => e.detail isa AbstractVector ? e.detail : Any[e.detail])
    Dict{String,Any}((k === :__all__ ? non_field_key() : string(k)) => Any[ErrorDetail(Juango.error_text(d), something(d.code, e.code, "invalid")) for d in v]
                     for (k, v) in e.details)
end

"Validate a plain serializer's data (DRF's Serializer.run_validation): each field, its validate_<field>, then the validators and `validate`."
function validate_plain!(b::BoundSerializer, s::Serializer)
    data = b.initial
    data === nothing && return Dict{String,Any}(non_field_key() => Any[ErrorDetail("No data provided", "null")])
    data isa AbstractDict || return Dict{String,Any}(non_field_key() => Any[ErrorDetail(format_message(kind_message(:nested, "invalid"), (datatype = json_type_name(data),)), "invalid")])
    errs = Dict{String,Any}()
    val = Dict{Symbol,Any}()
    for (n, f) in s.fields
        f.read_only && continue
        try
            v = run_validation(f, field_input(f, n, data, b), b)
            h = get(s.hooks, Symbol("validate_", n), nothing)
            h === nothing || (v = call_with_serializer(h, b, v))
            set_source!(val, f, n, v)
        catch e
            e isa SkipFieldValue && continue
            if e isa InvalidValue
                errs[string(n)] = e.detail
            elseif e isa ValidationError
                errs[string(n)] = validation_messages(e)
            else
                rethrow()
            end
        end
    end
    isempty(errs) || return errs
    attrs = val
    try
        h = get(s.hooks, :to_internal_value, nothing)
        h === nothing || (attrs = call_with_serializer(h, b, val, data))
        for v in get(s.hooks, :validators, Any[])
            r = call_with_serializer(v, b, attrs)
            r isa AbstractString && throw(InvalidValue(Any[r]))
        end
        h = get(s.hooks, :validate, nothing)
        if h !== nothing
            r = applicable(h, attrs, b.instance, b) ? h(attrs, b.instance, b) : applicable(h, attrs, b.instance) ? h(attrs, b.instance) : h(attrs)
            r isa AbstractDict && !isempty(r) && merge!(errs, serializer_error_dict(InvalidValue(Dict{String,Any}(
                (Symbol(k) === :__all__ ? non_field_key() : string(k)) => (v isa AbstractVector ? collect(Any, v) : Any[v]) for (k, v) in r))))
        end
    catch e
        e isa Union{InvalidValue,ValidationError} || rethrow()
        merge!(errs, serializer_error_dict(e))
    end
    b.validated = isempty(errs) ? attrs : Dict{Symbol,Any}()
    errs
end

"A nested serializer field's value: its serializer bound to the data, validated (a list of them with `many = true`)."
function nested_internal(f::SerializerField, data, b)
    s = f.opts[:serializer]
    ctx = bound_context(b)
    inst = nothing
    if get(f.opts, :many, false)
        (data isa AbstractString || !(data isa Union{AbstractVector,Tuple})) &&
            throw(InvalidValue(Dict{String,Any}(non_field_key() => Any[ErrorDetail(format_message(FIELD_MESSAGES[:many]["not_a_list"], (input_type = json_type_name(data),)), "not_a_list")])))
        isempty(data) && !get(f.opts, :allow_empty, true) && throw(InvalidValue(Dict{String,Any}(non_field_key() => Any[ErrorDetail(FIELD_MESSAGES[:many]["empty"], "empty")])))
        kids = [s(nothing; data = x, partial = bound_partial(b), context = ctx) for x in data]
        oks = [is_valid(k) for k in kids]
        all(oks) || throw(InvalidValue(list_errors(Any[k.errors for k in kids])))
        return Any[getfield(k, :validated) for k in kids]
    end
    kid = s(nothing; data = data, partial = bound_partial(b), context = ctx)
    is_valid(kid) || throw(InvalidValue(kid.errors))
    getfield(kid, :validated)
end

"Save a plain serializer: its `create` or `update` hook with the validated data and the extras (DRF's Serializer.save)."
function save_plain!(b::BoundSerializer, s::Serializer; attrs...)
    if b.many
        items = getfield(b, :items)
        vals = Any[merge(getfield(i, :validated), Dict{Symbol,Any}(attrs)) for i in items]
        if b.instance !== nothing
            h = get(s.hooks, :list_update, nothing)
            h === nothing && throw(ArgumentError("Serializers with many=true do not support multiple update by default, only multiple create. " *
                                                 "For updates it is unclear how to deal with insertions and deletions. If you need to support " *
                                                 "multiple update, give the serializer `list_update = (instances, attrs_list) -> objs`."))
            return b.instance = call_with_serializer(h, b, b.instance, vals)
        end
        h = get(s.hooks, :list_create, nothing)
        h === nothing || return b.instance = call_with_serializer(h, b, vals)
        objs = Any[]
        for (i, v) in zip(items, vals)
            c = get(s.hooks, :create, nothing)
            c === nothing && throw(ArgumentError("`create` must be implemented: Serializer(...; create = attrs -> obj)"))
            o = call_with_serializer(c, i, v)
            i.instance = o
            push!(objs, o)
        end
        return b.instance = objs
    end
    v = getfield(b, :validated)
    v isa AbstractDict && (v = merge(v, Dict{Symbol,Any}(attrs)))
    if b.instance === nothing
        h = get(s.hooks, :create, nothing)
        h === nothing && throw(ArgumentError("`create` must be implemented: Serializer(...; create = attrs -> obj)"))
        b.instance = call_with_serializer(h, b, v)
    else
        h = get(s.hooks, :update, nothing)
        h === nothing && throw(ArgumentError("`update` must be implemented: Serializer(...; update = (instance, attrs) -> obj)"))
        b.instance = call_with_serializer(h, b, b.instance, v)
    end
    b.instance
end

"A plain serializer's data: the instance shown; validated data shown; else the input as given (DRF's)."
function plain_data(b::BoundSerializer, s::Serializer)
    ctx = b.context
    if b.many
        items = getfield(b, :items)
        b.instance === nothing && !isempty(items) && return Any[plain_data(i, s) for i in items]
        b.instance === nothing && return Any[]
        return Any[to_representation(s, o, ctx) for o in (b.instance isa QuerySet ? fetch(b.instance) : b.instance)]
    end
    b.instance !== nothing && return to_representation(s, b.instance, ctx)
    b.initial === NO_DATA && return serializer_initial(s)
    if b.errs !== nothing && isempty(b.errs)
        return to_representation(s, b.validated, ctx)
    end
    data = b.initial
    data isa AbstractDict || return Dict{String,Any}()
    out = Dict{String,Any}()
    for (n, f) in s.fields
        f.read_only && continue
        v = field_input(f, n, data, b)
        v === NO_VALUE || (out[string(n)] = to_api_json(v))
    end
    out
end

# (the browsable API's forms and OPTIONS metadata for declared serializers: see restframework.jl, #543)
form_fields(s::Serializer) = NamedTuple[declared_form_field(f, n) for (n, f) in s.fields if !f.read_only && f.kind !== :hidden]
get_serializer_info(m::BaseMetadata, s::Serializer) =
    Dict{String,Any}(string(n) => get_field_info(m, f, n) for (n, f) in s.fields if f.kind !== :hidden)
"`get_field_info(metadata, field, name = nothing)`: a declared field's OPTIONS metadata (DRF's SimpleMetadata.get_field_info)."
get_field_info(m::BaseMetadata, f::SerializerField, n = nothing) = declared_metadata(f, n === nothing ? nothing : Symbol(n))
