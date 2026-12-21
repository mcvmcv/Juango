"""
    serializers.CharField(max_length = 100), serializers.EmailField(), ...

DRF's serializer fields, as `serializers.<Name>(...)` (their names are Juango's model fields' too). Every field takes
`read_only`, `write_only`, `required`, `default` (a value, a function, `CurrentUserDefault()` or
`CreateOnlyDefault(x)`), `initial`, `source` (an attribute's name, dotted `"plate.name"`, or `"*"` for the whole
object), `label`, `help_text`, `allow_null`, `validators` and `error_messages` (code => message, `{name}`s filled in),
as DRF's. The fields:

- `BooleanField()`; `CharField(; max_length, min_length, allow_blank = false, trim_whitespace = true)`, and as it
  `EmailField()`, `RegexField(regex)`, `SlugField(; allow_unicode = false)`, `URLField()`, `IPAddressField(; protocol = "both")`;
  `UUIDField(; format = "hex_verbose")` (or `"hex"`, `"int"`, `"urn"`).
- `IntegerField(; max_value, min_value)`, `BigIntegerField(; coerce_to_string)`, `FloatField(; max_value, min_value)`,
  `DecimalField(; max_digits, decimal_places, coerce_to_string, max_value, min_value, normalize_output = false)`.
- `DateTimeField(; format, input_formats)`, `DateField(...)`, `TimeField(...)` (`"iso-8601"` or a Julia `Dates` format;
  `format = nothing` shows the value itself), `DurationField(; format, max_value, min_value)`.
- `ChoiceField(choices; allow_blank = false)`, `MultipleChoiceField(choices; allow_empty = true)` (choices as values,
  `value => label` pairs, or groups `"Group" => [...]`), `FilePathField(path; match, recursive, allow_files, allow_folders)`.
- `FileField(; max_length, allow_empty_file, use_url)`, `ImageField(...)`.
- `ListField(; child, allow_empty = true, min_length, max_length)`, `DictField(; child, allow_empty = true)`,
  `HStoreField()`, `JSONField(; binary = false)`.
- `ReadOnlyField()`, `HiddenField(; default)` (always its default, never shown: `HiddenField(default = CurrentUserDefault())`),
  `SerializerMethodField(method = nothing)` (else the serializer's `get_<field>`), `Field(; to_representation, to_internal_value)`
  for a field of one's own.
- `PrimaryKeyRelatedField(; queryset, many = false)`, `SlugRelatedField(; slug_field, queryset, many = false)`,
  `StringRelatedField(; many = false)`: related objects (validated as the objects).
- `HyperlinkedRelatedField(; view_name, queryset, lookup_field = "pk", lookup_url_kwarg = lookup_field, format, many = false)`:
  a related object as its URL (`view_name` reversed, absolute with the request; see `api_reverse`), written by a URL that
  resolves to `view_name` (DRF's messages: "Invalid hyperlink - No URL match.", "... - Incorrect URL match.", "... -
  Object does not exist.", "Incorrect type. Expected URL string, received int."). `HyperlinkedIdentityField(; view_name,
  lookup_field = "pk")`: the object's own URL, read-only (a `HyperlinkedModelSerializer`'s `url`).

`serializers.Serializer`, `serializers.ModelSerializer`, `serializers.ValidationError`, `serializers.CurrentUserDefault`
and `serializers.CreateOnlyDefault` are JuangoREST's and Juango's own.
"""
module serializers

import ..JuangoREST
using ..JuangoREST: make_field, Serializer, ModelSerializer, CurrentUserDefault, CreateOnlyDefault, NO_VALUE
using Juango: ValidationError

Field(; to_representation = nothing, to_internal_value = nothing, kw...) =
    make_field(:custom; to_representation = to_representation, to_internal_value = to_internal_value, kw...)
ReadOnlyField(; kw...) = make_field(:readonly; read_only = true, kw...)
BooleanField(; kw...) = make_field(:bool; kw...)
CharField(; max_length = nothing, min_length = nothing, allow_blank::Bool = false, trim_whitespace::Bool = true, kw...) =
    make_field(:char; max_length, min_length, allow_blank, trim_whitespace, kw...)
EmailField(; max_length = nothing, min_length = nothing, allow_blank::Bool = false, trim_whitespace::Bool = true, kw...) =
    make_field(:email; max_length, min_length, allow_blank, trim_whitespace, kw...)
RegexField(regex; max_length = nothing, min_length = nothing, allow_blank::Bool = false, trim_whitespace::Bool = true, kw...) =
    make_field(:regex; regex, max_length, min_length, allow_blank, trim_whitespace, kw...)
SlugField(; allow_unicode::Bool = false, max_length = nothing, min_length = nothing, allow_blank::Bool = false, trim_whitespace::Bool = true, kw...) =
    make_field(:slug; allow_unicode, max_length, min_length, allow_blank, trim_whitespace, kw...)
URLField(; max_length = nothing, min_length = nothing, allow_blank::Bool = false, trim_whitespace::Bool = true, kw...) =
    make_field(:url; max_length, min_length, allow_blank, trim_whitespace, kw...)
IPAddressField(; protocol = "both", max_length = nothing, min_length = nothing, allow_blank::Bool = false, trim_whitespace::Bool = true, kw...) =
    make_field(:ip; protocol, max_length, min_length, allow_blank, trim_whitespace, kw...)
UUIDField(; format = "hex_verbose", kw...) = make_field(:uuid; format, kw...)
IntegerField(; max_value = nothing, min_value = nothing, kw...) = make_field(:int; max_value, min_value, kw...)
BigIntegerField(; max_value = nothing, min_value = nothing, coerce_to_string = nothing, kw...) =
    make_field(:bigint; max_value, min_value, coerce_to_string, kw...)
FloatField(; max_value = nothing, min_value = nothing, kw...) = make_field(:float; max_value, min_value, kw...)
DecimalField(; max_digits = nothing, decimal_places = nothing, coerce_to_string = nothing, max_value = nothing, min_value = nothing,
             normalize_output::Bool = false, kw...) =
    make_field(:decimal; max_digits, decimal_places, coerce_to_string, max_value, min_value, normalize_output, kw...)
DateTimeField(; format = NO_VALUE, input_formats = nothing, kw...) = make_field(:datetime; format, input_formats, kw...)
DateField(; format = NO_VALUE, input_formats = nothing, kw...) = make_field(:date; format, input_formats, kw...)
TimeField(; format = NO_VALUE, input_formats = nothing, kw...) = make_field(:time; format, input_formats, kw...)
DurationField(; max_value = nothing, min_value = nothing, kw...) = make_field(:duration; max_value, min_value, kw...)
ChoiceField(choices; allow_blank::Bool = false, kw...) = make_field(:choice; choices, allow_blank, kw...)
MultipleChoiceField(choices; allow_empty::Bool = true, allow_blank::Bool = false, kw...) =
    make_field(:multichoice; choices, allow_empty, allow_blank, kw...)
FilePathField(path; match = nothing, recursive::Bool = false, allow_files::Bool = true, allow_folders::Bool = false, kw...) =
    make_field(:filepath; path, match, recursive, allow_files, allow_folders, kw...)
FileField(; max_length = nothing, allow_empty_file::Bool = false, use_url = nothing, kw...) =
    make_field(:file; max_length, allow_empty_file, use_url, kw...)
ImageField(; max_length = nothing, allow_empty_file::Bool = false, use_url = nothing, kw...) =
    make_field(:image; max_length, allow_empty_file, use_url, kw...)
ListField(; child = nothing, allow_empty::Bool = true, min_length = nothing, max_length = nothing, kw...) =
    make_field(:list; child, allow_empty, min_length, max_length, kw...)
DictField(; child = nothing, allow_empty::Bool = true, kw...) = make_field(:dict; child, allow_empty, kw...)
HStoreField(; child = nothing, allow_empty::Bool = true, kw...) = make_field(:hstore; child, allow_empty, kw...)
JSONField(; binary::Bool = false, kw...) = make_field(:json; binary, kw...)
HiddenField(; kw...) = make_field(:hidden; kw...)
SerializerMethodField(method = nothing; kw...) = make_field(:method; method, kw...)
PrimaryKeyRelatedField(; queryset = nothing, many::Bool = false, allow_empty::Bool = true, kw...) =
    make_field(:pk_related; queryset, many, allow_empty, kw...)
SlugRelatedField(; slug_field, queryset = nothing, many::Bool = false, allow_empty::Bool = true, kw...) =
    make_field(:slug_related; slug_field, queryset, many, allow_empty, kw...)
StringRelatedField(; many::Bool = false, kw...) = make_field(:string_related; many, kw...)
HyperlinkedRelatedField(; view_name, queryset = nothing, lookup_field = "pk", lookup_url_kwarg = nothing, format = nothing,
                        many::Bool = false, allow_empty::Bool = true, kw...) =
    make_field(:hyperlinked_related; view_name = string(view_name), queryset, lookup_field = string(lookup_field),
               lookup_url_kwarg = string(something(lookup_url_kwarg, lookup_field)), format, many, allow_empty, kw...)
HyperlinkedIdentityField(; view_name, lookup_field = "pk", lookup_url_kwarg = nothing, format = nothing, kw...) =
    make_field(:hyperlinked_identity; view_name = string(view_name), lookup_field = string(lookup_field),
               lookup_url_kwarg = string(something(lookup_url_kwarg, lookup_field)), format, read_only = true, kw...)

end # module serializers

"""
    filters.SearchFilter(), filters.OrderingFilter(), filters.BaseFilterBackend

DRF's `rest_framework.filters`: `filter_backends = [filters.SearchFilter, filters.OrderingFilter]` (types or instances).
`filters.OrderingFilter` is the REST one (`?ordering=`); Juango's own `OrderingFilter` is django-filter's, for a
`FilterSet`. `DjangoFilterBackend` is here too, as django-filter's `rest_framework` module has it.
"""
module filters

import ..JuangoREST
const BaseFilterBackend = JuangoREST.BaseFilterBackend
const SearchFilter = JuangoREST.SearchFilter
const OrderingFilter = JuangoREST.RestOrderingFilter
const DjangoFilterBackend = JuangoREST.DjangoFilterBackend

end # module filters
