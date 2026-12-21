# API-wide settings: DRF's REST_FRAMEWORK setting and api_settings (#540) -------------------------------------
#
#     configure!(REST_FRAMEWORK = Dict(
#         "DEFAULT_AUTHENTICATION_CLASSES" => [TokenAuthentication(), SessionAuthentication()],
#         "DEFAULT_PERMISSION_CLASSES" => [IsAuthenticated],
#         "DEFAULT_PAGINATION_CLASS" => PageNumberPagination, "PAGE_SIZE" => 50,
#         "DEFAULT_THROTTLE_CLASSES" => [AnonRateThrottle, UserRateThrottle],
#         "DEFAULT_THROTTLE_RATES" => Dict("anon" => "100/day", "user" => "1000/day"),
#         "EXCEPTION_HANDLER" => my_exception_handler))
#     api_setting(:PAGE_SIZE)          # 50 (DRF's api_settings.PAGE_SIZE)
#
# Read when a request needs them, so `override_settings(REST_FRAMEWORK = ...)` takes effect at once.

"The built-in view name: a viewset's \"Sample List\" or \"Sample Instance\", a route's summary (DRF's get_view_name)."
get_view_name(view) = view.name
"The built-in view description: none (DRF's get_view_description reads a view's docstring)."
get_view_description(view) = view.description

"""
DRF's defaults (rest_framework/settings.py DEFAULTS), for the settings Juango reads. Classes may be given as types
(made with no arguments) or instances. Juango's differences: DEFAULT_RENDERER_CLASSES is JSON alone (add
`BrowsableAPIRenderer()` for the browsable API), and formats are `"iso-8601"` or a Julia `Dates` format
(`"dd/mm/yyyy"`), not strftime's.
"""
const REST_DEFAULTS = Dict{Symbol,Any}(
    :DEFAULT_RENDERER_CLASSES => () -> Any[JSONRenderer()],
    :DEFAULT_PARSER_CLASSES => () -> Any[JSONParser(), FormParser(), MultiPartParser()],
    :DEFAULT_AUTHENTICATION_CLASSES => () -> Any[SessionAuthentication(), BasicAuthentication()],
    :DEFAULT_PERMISSION_CLASSES => () -> Any[AllowAny()],
    :DEFAULT_THROTTLE_CLASSES => () -> Any[],
    :DEFAULT_VERSIONING_CLASS => () -> nothing,
    :DEFAULT_PAGINATION_CLASS => () -> nothing,
    :DEFAULT_CONTENT_NEGOTIATION_CLASS => () -> DefaultContentNegotiation(),
    :DEFAULT_METADATA_CLASS => () -> SimpleMetadata(),
    :DEFAULT_SCHEMA_CLASS => () -> AutoSchema(),
    :DEFAULT_FILTER_BACKENDS => () -> Any[],
    :DEFAULT_MISSING_DATA => () -> nothing,
    :DEFAULT_THROTTLE_RATES => () -> Dict{String,Any}("user" => nothing, "anon" => nothing),
    :PAGE_SIZE => () -> nothing,
    :SEARCH_PARAM => () -> "search",
    :ORDERING_PARAM => () -> "ordering",
    :DEFAULT_VERSION => () -> nothing,
    :ALLOWED_VERSIONS => () -> nothing,
    :VERSION_PARAM => () -> "version",
    :UNAUTHENTICATED_USER => () -> Juango.AnonymousUser,
    :UNAUTHENTICATED_TOKEN => () -> nothing,
    :VIEW_NAME_FUNCTION => () -> get_view_name,
    :VIEW_DESCRIPTION_FUNCTION => () -> get_view_description,
    :EXCEPTION_HANDLER => () -> exception_handler,
    :NON_FIELD_ERRORS_KEY => () -> "non_field_errors",
    :URL_FORMAT_OVERRIDE => () -> "format",
    :URL_FIELD_NAME => () -> "url",
    :DATE_FORMAT => () -> "iso-8601",
    :DATE_INPUT_FORMATS => () -> Any["iso-8601"],
    :DATETIME_FORMAT => () -> "iso-8601",
    :DATETIME_INPUT_FORMATS => () -> Any["iso-8601"],
    :TIME_FORMAT => () -> "iso-8601",
    :TIME_INPUT_FORMATS => () -> Any["iso-8601"],
    :COERCE_DECIMAL_TO_STRING => () -> true,
    :COERCE_BIGINT_TO_STRING => () -> false,
    :DURATION_FORMAT => () -> "django",
    :UNICODE_JSON => () -> true,
    :COMPACT_JSON => () -> true,
    :STRICT_JSON => () -> true,
    :LIST_SERIALIZER_ERRORS_AS_DICT => () -> true,
    :HTML_SELECT_CUTOFF => () -> 1000,
    :HTML_SELECT_CUTOFF_TEXT => () -> "More than {count} items...",
    :TEST_REQUEST_RENDERER_CLASSES => () -> Any[MultiPartRenderer(), JSONRenderer()],
    :TEST_REQUEST_DEFAULT_FORMAT => () -> "multipart",
    :UPLOADED_FILES_USE_URL => () -> get(Juango.settings, :UPLOADED_FILES_USE_URL, true),   # (also a setting of its own)
)
"Settings given as lists (DRF coerces tuples to lists), and those of them whose entries are classes."
const REST_LIST_SETTINGS = (:DEFAULT_RENDERER_CLASSES, :DEFAULT_PARSER_CLASSES, :DEFAULT_AUTHENTICATION_CLASSES,
                            :DEFAULT_PERMISSION_CLASSES, :DEFAULT_THROTTLE_CLASSES, :DEFAULT_FILTER_BACKENDS,
                            :DATE_INPUT_FORMATS, :DATETIME_INPUT_FORMATS, :TIME_INPUT_FORMATS, :ALLOWED_VERSIONS,
                            :TEST_REQUEST_RENDERER_CLASSES)
const REST_CLASS_LIST_SETTINGS = (:DEFAULT_RENDERER_CLASSES, :DEFAULT_PARSER_CLASSES, :DEFAULT_AUTHENTICATION_CLASSES,
                                  :DEFAULT_PERMISSION_CLASSES, :DEFAULT_THROTTLE_CLASSES, :DEFAULT_FILTER_BACKENDS,
                                  :TEST_REQUEST_RENDERER_CLASSES)
"Settings DRF has removed: naming one is an error (DRF's RuntimeError)."
const REST_REMOVED_SETTINGS = ("PAGINATE_BY", "PAGINATE_BY_PARAM", "MAX_PAGINATE_BY")
const NO_REST_SETTING = :__no_rest_setting__

function rest_lookup(rf, k::Symbol)
    rf isa NamedTuple && return haskey(rf, k) ? rf[k] : NO_REST_SETTING
    rf isa AbstractDict || throw(Juango.ImproperlyConfigured("The REST_FRAMEWORK setting must be a Dict (or a named tuple), not $(typeof(rf))."))
    haskey(rf, String(k)) ? rf[String(k)] : haskey(rf, k) ? rf[k] : NO_REST_SETTING
end

"""
    api_setting(name)

A REST framework setting (DRF's `api_settings.NAME`): the project's `REST_FRAMEWORK` setting (a Dict by name, as DRF's,
`Dict("PAGE_SIZE" => 50)`, or with Symbol keys, or a named tuple) else DRF's default. List settings come as vectors, and
classes given as types are made (`IsAuthenticated` is `IsAuthenticated()`). Read on each use, so
`override_settings(REST_FRAMEWORK = ...)` applies at once. Juango reads:

- `DEFAULT_AUTHENTICATION_CLASSES` (session, then Basic), `DEFAULT_PERMISSION_CLASSES` (AllowAny), `DEFAULT_THROTTLE_CLASSES`
  (none) and `DEFAULT_THROTTLE_RATES` (`Dict("anon" => "100/day", "user" => ..., "<scope>" => ...)`): what an API and its
  viewsets leave out.
- `DEFAULT_PAGINATION_CLASS` (none) and `PAGE_SIZE`; `DEFAULT_FILTER_BACKENDS` (none named: a viewset's search,
  ordering and filterset filters all run; naming `SearchFilter`, `filters.OrderingFilter` or `DjangoFilterBackend` runs
  only those named, as DRF's); `SEARCH_PARAM`, `ORDERING_PARAM`.
- `DEFAULT_MISSING_DATA` (`nothing`): `request_data(req)` for a request without a body (not a form's).
- `DEFAULT_VERSIONING_CLASS`, `DEFAULT_VERSION`, `ALLOWED_VERSIONS`, `VERSION_PARAM`.
- `DEFAULT_RENDERER_CLASSES` (JSON), `DEFAULT_PARSER_CLASSES` (JSON, form, multipart), `DEFAULT_CONTENT_NEGOTIATION_CLASS` (`DefaultContentNegotiation()`), `DEFAULT_METADATA_CLASS` (`SimpleMetadata()`; `nothing`: OPTIONS gives 405), `DEFAULT_SCHEMA_CLASS` (`AutoSchema()`: what describes viewsets in the OpenAPI document), `URL_FORMAT_OVERRIDE` (`format`), `URL_FIELD_NAME` (`url`).
- `UNAUTHENTICATED_USER` (`AnonymousUser`; a function or type called for it, or `nothing`), `UNAUTHENTICATED_TOKEN`.
- `EXCEPTION_HANDLER` (`exception_handler`), `NON_FIELD_ERRORS_KEY` (`non_field_errors`), `VIEW_NAME_FUNCTION` and
  `VIEW_DESCRIPTION_FUNCTION` (each takes a view with `name`, `description`, `path` and `viewset`, for OPTIONS and the
  browsable API).
- `DATE_FORMAT`, `DATETIME_FORMAT`, `TIME_FORMAT` (`"iso-8601"`, `nothing` the same, or a `Dates` format such as
  `"dd/mm/yyyy HH:MM"`), their `..._INPUT_FORMATS` lists, `COERCE_DECIMAL_TO_STRING` (`true`), `COERCE_BIGINT_TO_STRING` (`false`),
  `DURATION_FORMAT` (`"django"`, `"iso-8601"` or `nothing`), `UPLOADED_FILES_USE_URL`.
- `UNICODE_JSON` (`true`; `false` escapes non-ASCII), `COMPACT_JSON` (`true`; `false` writes `", "` and `": "`),
  `STRICT_JSON` (`true`: NaN and infinities are written as null and refused by the JSON parser; `false` writes and reads
  `NaN`, `Infinity`, `-Infinity`): `JSONRenderer` and `JSONParser`'s defaults.
- `LIST_SERIALIZER_ERRORS_AS_DICT` (`true`: a `many = true` serializer's errors are a Dict by the failing items' indexes,
  from 0; `false`: a list with an empty Dict for each valid item).
- `TEST_REQUEST_DEFAULT_FORMAT` (`"multipart"`) and `TEST_REQUEST_RENDERER_CLASSES` (`MultiPartRenderer()`,
  `JSONRenderer()`): how `APIClient` and `APIRequestFactory` encode a request's data (`format = "json"`).
- `HTML_SELECT_CUTOFF` (1000; `nothing` for no limit) and `HTML_SELECT_CUTOFF_TEXT` (`"More than {count} items..."`): the
  browsable API's selects for relations.

A name that isn't one of these is an error, as DRF's "Invalid API setting".
"""
function api_setting(name)
    k = Symbol(name)
    rf = get(Juango.settings, :REST_FRAMEWORK, nothing)
    v = NO_REST_SETTING
    if rf !== nothing
        for r in REST_REMOVED_SETTINGS
            rest_lookup(rf, Symbol(r)) === NO_REST_SETTING ||
                throw(Juango.ImproperlyConfigured("The '$r' setting has been removed. Please refer to " *
                                                  "'https://www.django-rest-framework.org/api-guide/settings/' for available settings."))
        end
        v = rest_lookup(rf, k)
    end
    if v === NO_REST_SETTING
        d = get(REST_DEFAULTS, k, nothing)
        d === nothing && throw(ArgumentError("Invalid API setting: '$k'"))
        v = d()
    end
    if k in REST_LIST_SETTINGS && v !== nothing
        v = Any[k in REST_CLASS_LIST_SETTINGS ? as_instance(x) : x for x in (v isa Union{AbstractVector,Tuple} ? v : [v])]
    elseif k in (:DEFAULT_PAGINATION_CLASS, :DEFAULT_VERSIONING_CLASS, :DEFAULT_CONTENT_NEGOTIATION_CLASS, :DEFAULT_METADATA_CLASS,
                 :DEFAULT_SCHEMA_CLASS)
        v = as_instance(v)
    end
    v
end

"""
DRF's rest_framework.W001: PAGE_SIZE without DEFAULT_PAGINATION_CLASS does nothing (a viewset's own `pagination`
takes it, though).
"""
function rest_pagination_check()
    rf = get(Juango.settings, :REST_FRAMEWORK, nothing)
    rf === nothing && return Juango.CheckMessage[]
    api_setting(:PAGE_SIZE) !== nothing && api_setting(:DEFAULT_PAGINATION_CLASS) === nothing || return Juango.CheckMessage[]
    [Juango.CheckMessage(:warning, "You have specified a default PAGE_SIZE pagination rest_framework setting, " *
                                   "without specifying also a DEFAULT_PAGINATION_CLASS.";
                         id = "rest_framework.W001",
                         hint = "The default for DEFAULT_PAGINATION_CLASS is nothing. If you wish to define PAGE_SIZE globally " *
                                "whilst defining pagination on a per-viewset basis you may silence this check.")]
end
