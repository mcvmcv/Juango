# JuangoREST

APIs for [Juango](../../README.md): the typed API (django-ninja's and FastAPI's idea: handlers whose argument
types validate the input and produce OpenAPI 3.1 docs), and on it Django REST framework's model serializers,
viewsets, permissions, pagination, filtering, throttling, versioning, renderers and token authentication.

It's a package of its own, in Juango's repository, so projects without an API don't load it:

```toml
# a project's Project.toml
[deps]
Juango = "05cba04f-b8df-4159-83db-d292e8d0197f"
JuangoREST = "58705131-df80-4a16-bbf6-9b429fe1652f"
```

```julia
using Juango, JuangoREST
```

Its tests run with Juango's (`julia --project=test test/runtests.jl` from Juango's root), or on their own:
`julia --project=test lib/JuangoREST/test/django_restframework.jl` (and `drf_serializers.jl`, `drf_views.jl`, `drf_routers.jl`, `typedapi.jl`).

## The typed API (django-ninja style)

django-ninja's idea: a handler's argument types validate the input and produce OpenAPI docs. Django REST framework's serializers and viewsets (below) are built on it.

```julia
api = API(title = "Lab API", version = "1")
struct SampleIn; name::String; volume_ul::Float64; plate_id::Int; end
struct SampleOut; id::Int; name::String; well::String; end

get(api, "/samples/{id}"; response = SampleOut) do req, id::Int
    s = get_object_or_404(Sample; id); SampleOut(s.id, s.name, s.well)
end
post(api, "/samples"; status = 201, response = SampleOut) do req, body::SampleIn
    s = create(Sample; name = body.name, volume_ul = body.volume_ul, plate_id = body.plate_id)
    SampleOut(s.id, s.name, s.well)
end
search(req, q::String, limit::Union{Int,Nothing} = nothing) = paginate_api(filter(Sample; name__icontains = q), req)
get(search, api, "/samples/search"; response = ModelSchema(Sample; fields = [:id, :name], many = true))
route!(api, "DELETE", "/samples/{id}"; status = 204) do req, id::Int ... end

urlpatterns = [path("api/", api_urls(api))]        # and api/openapi.json, api/docs (Swagger UI)
```

- **Parameters** come from the handler's arguments after `req`: a name in the path (`{id}`) is a path parameter; a struct (or a vector of them) is the JSON body, decoded with nested structs, vectors, dicts, enums (by name), dates, UUIDs and Decimals; anything else is a query parameter (`Vector{T}` for a repeated one). `Union{T,Nothing}` or a default makes one optional.
- **Bad input** is a 422 listing every problem with where it is, as ninja and FastAPI answer: `{"detail": [{"loc": ["body", "wells", 0, "col"], "msg": "field required"}, ...]}`. Unknown fields are reported too.
- **Replies** are encoded from structs, named tuples, dicts, vectors, models and querysets (through `ModelSchema(Model; fields)`); an `HttpResponse` goes out as it is. `paginate_api(items, req)` pages a list with `?limit=&offset=`.
- **Auth:** `API(; auth = api_key_auth(key -> user))`, `bearer_auth(token -> user)`, `session_auth`, `token_auth`, a scheme such as `BasicAuthentication()`, or a list of them tried in order, per API or per route (`auth = false` for a public one); the result is in `req.meta[:api_auth]` (and `req.user` when it's a user), and a typed route answers 401 when none of them authenticates the request (bad credentials say why: `{"detail": "Invalid token."}`), with the scheme's `WWW-Authenticate` when it has one. A session's unsafe requests must pass the CSRF check. `add_router!(api, "/plates", plates_api)` nests one API in another.
- **OpenAPI 3.1** is served at `openapi.json` (`openapi_schema(api)`), with schemas from the struct types and `ModelSchema`s, and Swagger UI at `docs`.

## REST framework: serializers and viewsets

Django REST framework's core, on the typed API: model serializers that validate and save, and
viewsets that give a model's endpoints from one declaration.

```julia
SampleSerializer = ModelSerializer(Sample; fields = [:id, :name, :volume, :plate, :tags, :created],
                                   related = (; plate = :slug), computed = (; label = s -> uppercase(s.name)))
ser = SampleSerializer(data = Dict("name" => "S1", "plate" => "p1", "tags" => [1, 2]))
is_valid(ser) ? save!(ser; owner = req.user) : ser.errors      # Dict("name" => ["This field is required."], ...)
SampleSerializer(sample).data                                  # Dict("id" => 1, "name" => "S1", "plate" => "p1", ...)

samples = ModelViewSet(Sample; serializer = SampleSerializer, permissions = [IsAuthenticatedOrReadOnly()],
                       pagination = PageNumberPagination(page_size = 50))
action!(samples, "archive"; detail = true, methods = ["POST"]) do req, sample
    sample.archived = true; save!(sample); Dict("status" => "archived")
end
api = API(title = "Lab API")
add_viewset!(api, "samples", samples)          # samples, samples/{pk}, samples/{pk}/archive
urlpatterns = [path("api/", api_urls(api))]    # plus the API root (api/), openapi.json and docs
```

- **Serializers** (`ModelSerializer`): called like DRF's, `S(obj)`, `S(data = d)`, `S(obj; data = d, partial = true)`, `S(objs; many = true)`; then `is_valid` (`raise_exception = true` throws), `.errors`, `.validated_data`, `save!(ser; attrs...)` and `.data`. Validation is DRF's for each field (required, null, blank, max_length, a value of the wrong type, with DRF's messages; text is trimmed, as DRF's CharField) and then the model's own (choices, validators, unique and unique_together, a foreign key's row existing); `.validated_data` has foreign keys and many-to-many fields as the related objects; errors are `{"field": ["message"]}` with `non_field_errors` for the rest. The id and non-editable fields are read-only, and so is anything in `read_only`; `write_only` fields aren't shown. Foreign keys and many-to-many fields are by primary key, by a field of the related model (`related = (; plate = :slug)`, written by it too), or `:str` (read-only). `computed` values (DRF's SerializerMethodField) take the object, or the object and the request. `nested = (; plate = PlateSerializer)` shows a related object with its serializer (read-only on a foreign key); on a reverse relation, `nested = (; samples = SampleSerializer)` writes the children too (rows with an `id` update it, rows without one are created, children left out are deleted). `validate = (attrs, instance) -> ...` checks across fields. Decimals are shown to their places (`"4.50"`). `querysets = (; plate = filter(Plate; archived = false), tags = req -> filter(Tag; owner = req.user))` limits the rows a foreign key or many-to-many field may be written with (DRF's `queryset` argument; a function takes the request, as DRF's `get_queryset`): any other is "does not exist". Without it any row of the related model may be linked.
  As DRF's Meta options and methods (#538): `extra_kwargs = (; name = (; min_length = 3, error_messages = Dict("blank" => "Name it.")), plate = (; required = false))`
  (`read_only`, `write_only`, `required`, `default`, `allow_null`, `allow_blank`, `trim_whitespace`, `max_length`, `min_length`,
  `max_value`, `min_value`, `validators`, `error_messages`, `label`, `help_text`, `queryset`), `read_only_fields = [...]`, `depth = 1`
  (relations shown as nested objects, read-only), and declared fields as a plain `Serializer`'s: `renamed = serializers.CharField(source = "name")`
  (the model's validation of `name` is reported under `renamed`), `plate_name = serializers.CharField(source = "plate.name", read_only = true)`,
  `owner = serializers.HiddenField(default = CurrentUserDefault())` (saved, and checked by unique_together; `CreateOnlyDefault(x)` only on
  create), `samples = SampleSerializer(many = true, read_only = true)`. Hooks by DRF's method names: `validate_<field> = value -> value`,
  `get_<field>`, `validators`, `to_internal_value`, `to_representation = (data, obj) -> data`, `create = attrs -> obj` and
  `update = (instance, attrs) -> obj` (instead of the plain save), `list_create`/`list_update`; each may take the bound serializer last.
  `S(obj; fields = [:id, :name])` narrows one use (DRF's dynamic fields). With `many = true`, `allow_empty = false`, `max_length` and
  `min_length` limit the list, and saving with instances needs `list_update` (DRF's ListSerializer refuses bulk updates otherwise).
- **Plain serializers** (DRF's `Serializer`), with DRF's fields in the `serializers` module (`serializers.CharField`, so they
  don't clash with Juango's model fields):

  ```julia
  CommentSerializer = Serializer(email = serializers.EmailField(), content = serializers.CharField(max_length = 200),
                                 created = serializers.DateTimeField(read_only = true),
                                 validate_content = v -> (occursin("spam", v) && throw(ValidationError("No spam.")); v),
                                 create = attrs -> Comment(; attrs...), update = (c, attrs) -> (c.content = attrs[:content]; c))
  ser = CommentSerializer(data = Dict("email" => "foobar", "content" => "x"))
  is_valid(ser)      # false; ser.errors == Dict("email" => ["Enter a valid email address."])
  ```

  The fields: `BooleanField`, `CharField` (`max_length`, `min_length`, `allow_blank`, `trim_whitespace`), `EmailField`,
  `RegexField(regex)`, `SlugField`, `URLField`, `IPAddressField(protocol = "both")`, `UUIDField(format)`, `IntegerField`,
  `BigIntegerField`, `FloatField` (`max_value`, `min_value`), `DecimalField(max_digits, decimal_places, coerce_to_string)`,
  `DateTimeField`, `DateField`, `TimeField` (`format`, `input_formats`), `DurationField`, `ChoiceField(choices)`,
  `MultipleChoiceField(choices)`, `FilePathField(path)`, `FileField`, `ImageField`, `ListField(child)`, `DictField(child)`,
  `HStoreField`, `JSONField(binary)`, `ReadOnlyField`, `HiddenField(default)`, `SerializerMethodField` (the serializer's
  `get_<field> = obj -> ...`), `PrimaryKeyRelatedField(queryset)`, `SlugRelatedField(slug_field, queryset)`, `StringRelatedField`,
  and `Field(to_representation, to_internal_value)` for one's own. Each takes DRF's `read_only`, `write_only`, `required`,
  `default` (a value, a function, `CurrentUserDefault()`, `CreateOnlyDefault(x)`), `allow_null`, `source` (`"plate.name"`, or
  `"*"` for the whole object), `validators`, `error_messages`, `label`, `help_text` and `initial`, with DRF's messages. A
  serializer nests as a field (`plate = PlateSerializer`, `wells = WellSerializer(many = true, read_only = true)`). Hooks are
  named as DRF's methods: `validate_<field>` (returns the value), `validate = (attrs, instance) -> ...` (throw a
  `ValidationError`, or change `attrs` in place), `validators`, `create`, `update`, `to_representation = (data, obj) -> data`,
  `to_internal_value = (attrs, data) -> attrs`, `list_create`/`list_update` for `many = true`. `Serializer(Parent; more...)`
  inherits (`field = nothing` drops one). Errors are DRF's: `{"field": ["..."]}`, nested Dicts and lists for nested data (a
  list's by index), `NON_FIELD_ERRORS_KEY`'s for the rest; `is_valid(ser; raise_exception = true)` throws a `ValidationError`,
  or an `APIException(400, errors)` when they're nested, either answered with them as they are. Each message is a
  `JuangoREST.ErrorDetail` with its code (DRF's: it reads and compares as the text, `.code` is `"required"`, `"blank"`,
  `"max_length"`, a model's `"unique"`, a Juango `ValidationError`'s own code, or `"invalid"` for a message without one);
  `get_codes(ser.errors)` and `get_full_details(ser.errors)` (or of the exception, or any `APIException`) give
  `{"field": ["required"]}` and `{"field": [{"message": ..., "code": ...}]}`, for an `EXCEPTION_HANDLER` of your own.
- **Viewsets** (`ModelViewSet`, `ReadOnlyModelViewSet`): list, create (201), retrieve, update (PUT, every required field), partial update (PATCH) and destroy (204), with 400, 403, 404 answers in DRF's words (`"No Sample matches the given query."`). `queryset` may be a function of the request; `filter_queryset = (qs, req) -> qs` narrows lists and lookups; `lookup = :slug` finds objects by another field (DRF's `lookup_field`), from the URL's `{lookup_url_kwarg}` (`lookup` by default) matching `lookup_value_regex`; `get_object = view -> obj` finds them your own way; `get_serializer = (req, action) -> serializer` picks one per action; `perform_create = (ser, req) -> save!(ser; owner = req.user)` (and `perform_update`, `perform_destroy`) replace the plain saves. `action!` adds routes (DRF's `@action`), on the list or, with `detail = true`, on one object (`url_path`, `url_name`). An action of your own replaces the built-in one (DRF's overridden methods): `list = req -> ...`, `create = req -> ...`, `retrieve = (req, pk) -> ...`, `update`, `partial_update`, `destroy`.
  `GenericViewSet(Model; actions = [:list, :retrieve], ...)` is DRF's GenericViewSet with the mixins you pick, and `ViewSet(; list = req -> ..., retrieve = (req, pk) -> ..., basename = ...)` DRF's ViewSet without a model. In any handler, DRF's GenericAPIView methods take the request: `get_queryset(req)`, `filter_queryset(req, qs)`, `get_object(req)`, `get_serializer(req, obj; data = request_data(req))`, `paginate_queryset(req, qs)` and `get_paginated_response(req, data)`; `current_view(req)` is DRF's `self` (`.action`, `.kwargs`, `.viewset`), `request_data(req)` DRF's `request.data` (also in typed routes) and `query_params(req)` its `request.query_params`.
- **Generic views** (DRF's generics), for `urlpatterns`: `path("samples/", ListCreateAPIView(Sample; serializer = S))`, `path("samples/<int:pk>/", RetrieveUpdateDestroyAPIView(Sample; serializer = S))`, and `ListAPIView`, `CreateAPIView`, `RetrieveAPIView`, `UpdateAPIView`, `DestroyAPIView`, `RetrieveUpdateAPIView`, `RetrieveDestroyAPIView`; `GenericAPIView(Model; get = req -> ..., post = req -> ...)` with methods of your own, or `GenericAPIView(; get = ...)` without a model (DRF's APIView). They take a viewset's options (the model may come from `queryset`) and an API's `renderers`, `parsers`, `versioning`, `exception_handler` and `csrf`. As DRF's, PUT to an object that isn't there is 404, not a create.
- **Routes and URLs** (DRF's routers): a viewset's URLs are named `"<basename>-list"`, `"<basename>-detail"` and `"<basename>-<url_name>"` for its actions (`add_viewset!(api, "samples", vs; basename = "sample")`; the model's name in lower case by default), the API root `"api-root"`, a typed route by its `name`; `api_urls(api; namespace = "v1")` puts them in a namespace. `reverse_url("sample-detail"; pk = 1)`, or `api_reverse("sample-detail", req; pk = 1)` (DRF's `reverse`: absolute, in the request's version) and `reverse_action(req, "list")` in a viewset. `API(...; trailing_slash = true)` gives DRF's default `samples/` URLs (without it, `samples`). Format suffixes (DRF's DefaultRouter): `samples.json`, `samples/1.api` for the API's renderers' formats (`api_urls(api; format_suffixes = false)` turns them off), and `format_suffix_patterns(urlpatterns; allowed = ["json", "html"])` for your own views (they get a `format` keyword).
- **Hyperlinked serializers**: `HyperlinkedModelSerializer(Sample; fields = [:url, :name, :plate, :tags])` shows the object as its `url` (`URL_FIELD_NAME`), reversing `"sample-detail"`, and its relations as the related objects' URLs (`"plate-detail"`), written back by URL (DRF's messages: "Invalid hyperlink - No URL match.", "Invalid hyperlink - Incorrect URL match.", "Invalid hyperlink - Object does not exist.", "Incorrect type. Expected URL string, received int."); `extra_kwargs = (; url = (; view_name = ..., lookup_field = "slug"))` changes the view names and lookups. `serializers.HyperlinkedRelatedField(view_name, queryset, lookup_field, many)` and `serializers.HyperlinkedIdentityField(view_name)` declare them on any serializer. URLs are absolute with a request in the context (a viewset's), relative without.
- **Files** (DRF's FileField and ImageField): a file or image field takes an upload from a multipart request (or an `UploadedFile` in the data), stored when the object is saved, with an image's `width_field`/`height_field` filled in, and DRF's messages for what isn't one ("The submitted data was not a file. Check the encoding type on the form.", "The submitted file is empty.", a name too long, "Upload a valid image. ..."). It's shown as the file's URL, absolute with a request, or `null`; `ModelSerializer(...; use_url = false)` or the `UPLOADED_FILES_USE_URL = false` setting shows the stored name.
- **Authentication** (DRF's authentication classes): a viewset tries its schemes in order, `authentication = [...]` on the viewset, else the API's `auth`, else DRF's defaults, `SessionAuthentication()` then `BasicAuthentication()` (the `DEFAULT_AUTHENTICATION_CLASSES` setting). The first to recognise the request's credentials gives `req.user` (and `request_auth(req)`, DRF's `request.auth`: the token for `TokenAuthentication()`); a request with none is anonymous and the permissions decide, so `AllowAny`, `IsAuthenticatedOrReadOnly` and `DjangoModelPermissionsOrAnonReadOnly` serve anonymous reads under token auth too. `RemoteUserAuthentication()` takes the user a front-end server names in its `Remote-User` header (the `REMOTE_USER_HEADER` setting, or `header = "..."`), through `RemoteUserBackend()`. Bad credentials fail whatever the permissions (`"Invalid token."`, `"Invalid username/password."`, `"User inactive or deleted."`): 401 with the first scheme's `WWW-Authenticate` (`Token`, `Basic realm="api"`), or 403 when it has none. A session's user counts only where `SessionAuthentication` is among the schemes, and its unsafe requests must pass the CSRF check. Your own scheme: subtype `BaseAuthentication` and define `authenticate_request(s, req)` (`nothing`, `(user, auth)`, or `throw(AuthenticationFailed("..."))`) and optionally `authenticate_header(s, req)`.
- **Permissions** (DRF's classes, instances or types; without any, the API's or `DEFAULT_PERMISSION_CLASSES`, AllowAny by default): `AllowAny()`, `IsAuthenticated()`, `IsAdminUser()`, `IsAuthenticatedOrReadOnly()`, `DjangoModelPermissions()` (add, change and delete permissions by method), `DjangoModelPermissionsOrAnonReadOnly()` and `DjangoObjectPermissions()` (the same permissions on the object too, through an object-permission backend such as Juango's guardian `ObjectPermissionBackend()`; a user who may not read the object gets 404). `perms_map = Dict("GET" => ["%(app_label)s.view_%(model_name)s"], ...)` changes the permissions each method needs, as a DRF subclass's. Combine them with `&`, `|` and `~`, as DRF's: `permissions = [IsAdminUser | (IsAuthenticated & ReadOnly())]`, `~IsAuthenticated`. Your own: subtype `BasePermission` and define `has_permission(p, req, view)` and/or `has_object_permission(p, req, view, obj)` (`view.action` is the action's name), and `permission_message(p)` for its 403. A permission's no to an anonymous request is 401 "Authentication credentials were not provided." with the first scheme's `WWW-Authenticate`, or 403 when it has none (with no schemes at all, the permission's message), as DRF's.
- **Pagination** (DRF's, with its options as keywords): `PageNumberPagination(page_size = 100, page_query_param = "page", page_size_query_param = nothing, max_page_size = nothing, last_page_strings = ("last",), django_paginator_class = Paginator, invalid_page_message = "Invalid page.")` (`?page=2`, `?page=last`) or `LimitOffsetPagination(default_limit = 100, limit_query_param = "limit", offset_query_param = "offset", max_limit = nothing)`, giving `{"count", "next", "previous", "results"}` with absolute links (other query parameters kept), or `CursorPagination(page_size = 100, ordering = "-created", cursor_query_param = "cursor", page_size_query_param = nothing, max_page_size = nothing)` (an opaque `?cursor=`, no count, pages that stay put as rows are added; `ordering` may name several fields, the primary key breaks ties so equal values are never skipped, and a viewset's `ordering_fields`/`ordering` give it when set, as DRF's OrderingFilter). Without a page size they take the `PAGE_SIZE` setting, and without that the list isn't paged, as DRF's. A view's `pagination` (or `DEFAULT_PAGINATION_CLASS`) may be an instance or a type; each request pages with its own copy. Called directly they page querysets and vectors: `paginate_queryset(p, qs, req)`, then `get_paginated_response(p, data)`, `get_next_link(p)`, `get_previous_link(p)`, `get_paginated_response_schema(p, schema)` (used for a paged list in `openapi.json`), `get_html_context(p)` and `to_html(p)` (the browsable API's page controls; `template = nothing` hides them, a template's name draws them). A pagination of your own subtypes `BasePagination` and defines `paginate_queryset` and `get_paginated_response` (it may keep a built-in one inside and change only the answer, as DRF's header-based pagination: see `BasePagination`). In an action, `paginate_queryset(req, qs)` and `get_paginated_response(req, data)` use the view's.
- **Filtering** (DRF's filter backends, on lists and the object routes): `search_fields = [:note, "plate__name", "=code", "^name"]` (`?search=red apple`: each term matches one of the fields), `ordering_fields = [:name, :created]` or `:__all__` with `ordering = "-created"` as the default (`?ordering=-created,name`), `filterset_fields = [:plate, :status]` or `filterset = (qs, req) -> FilterSet(...)` (`?status=done`, a bad value is 400), and `filter_backends = [(qs, req, viewset) -> qs]` for your own.
- **Throttling**: `throttles = [AnonRateThrottle("100/day"), UserRateThrottle("1000/day"), ScopedRateThrottle("uploads", "10/hour")]` on a viewset, an action, an API or a typed route: past the rate, 429 with `Retry-After`. Without a rate, `DEFAULT_THROTTLE_RATES`' for `"anon"`, `"user"` or the scope (`ScopedRateThrottle()` takes the viewset's `throttle_scope`). The history is kept in the cache. Your own: subtype `BaseThrottle` and define `throttle_wait(t, req, view)` (`nothing`, or the seconds to wait).
- **Exceptions**: DRF's exception classes, thrown from any of an API's code: `ParseError`, `AuthenticationFailed`, `NotAuthenticated`, `NotFound`, `MethodNotAllowed(method)`, `NotAcceptable`, `UnsupportedMediaType(media_type)`, `Throttled(wait)`, or `APIException(409, "Busy.")` (a Dict or list body, `code`, `headers`); all subtypes of `APIException`, with `status`, `detail`, `code` and `headers`. A `ValidationError` answers 400 with its errors, `Http404` 404 and `PermissionDenied` 403, with their messages. `exception_handler(exc, context)` is DRF's handler; your own (`EXCEPTION_HANDLER`, or `API(...; exception_handler = f)`) takes the exception and `context` (`:request`, `:view`, `:kwargs`) and returns a response, or `nothing` for a 500. `server_error` and `bad_request` are DRF's JSON error views.
- **Parsers**: bodies may be JSON (`JSONParser()`; `JSONParser(strict = false)` takes NaN and Infinity) or a form (`FormParser()`, `MultiPartParser()` with its files), or a raw file (`FileUploadParser()`: `request_data(req)["file"]`, named by the URL's `{filename}` or the Content-Disposition header); anything else is 415. `API(...; parsers = [JSONParser()])` or `DEFAULT_PARSER_CLASSES` narrows them; your own: subtype `BaseParser` and define `parser_media_type(p)` and `parse_request(p, req)`.
- **Settings** (DRF's `REST_FRAMEWORK` setting, read on each request, so `override_settings` applies; `api_setting(:PAGE_SIZE)` reads one):

  ```julia
  configure!(REST_FRAMEWORK = Dict(
      "DEFAULT_AUTHENTICATION_CLASSES" => [TokenAuthentication(), SessionAuthentication()],
      "DEFAULT_PERMISSION_CLASSES" => [IsAuthenticated],              # types or instances
      "DEFAULT_PAGINATION_CLASS" => PageNumberPagination, "PAGE_SIZE" => 50,
      "DEFAULT_THROTTLE_CLASSES" => [AnonRateThrottle, UserRateThrottle],
      "DEFAULT_THROTTLE_RATES" => Dict("anon" => "100/day", "user" => "1000/day"),
      "EXCEPTION_HANDLER" => my_handler))
  ```

  What an API, viewset or typed route leaves out comes from them: `DEFAULT_AUTHENTICATION_CLASSES` (the session, then Basic), `DEFAULT_PERMISSION_CLASSES` (AllowAny), `DEFAULT_THROTTLE_CLASSES`/`DEFAULT_THROTTLE_RATES`, `DEFAULT_PAGINATION_CLASS`/`PAGE_SIZE` (`pagination = false` opts a viewset out), `DEFAULT_FILTER_BACKENDS`, `DEFAULT_VERSIONING_CLASS`/`DEFAULT_VERSION`/`ALLOWED_VERSIONS`/`VERSION_PARAM`, `DEFAULT_RENDERER_CLASSES` (JSON alone: unlike DRF's, the browsable API is opt-in), `DEFAULT_PARSER_CLASSES`, `DEFAULT_CONTENT_NEGOTIATION_CLASS`, `DEFAULT_METADATA_CLASS`. Also `SEARCH_PARAM`, `ORDERING_PARAM`, `URL_FORMAT_OVERRIDE`, `NON_FIELD_ERRORS_KEY`, `UNAUTHENTICATED_USER`/`UNAUTHENTICATED_TOKEN`, `EXCEPTION_HANDLER`, `VIEW_NAME_FUNCTION`/`VIEW_DESCRIPTION_FUNCTION`, `DATE_FORMAT`/`DATETIME_FORMAT`/`TIME_FORMAT` and their `..._INPUT_FORMATS` (`"iso-8601"` or a Julia `Dates` format such as `"dd/mm/yyyy HH:MM"`; ISO datetimes are shown in the current time zone, as DRF's), `COERCE_DECIMAL_TO_STRING` and `UPLOADED_FILES_USE_URL`. `API(...; permissions = [...], throttles = [...])` sets them for one API's typed routes and viewsets, and `route!(...; permissions, throttles)` for one route. `manage.jl check` warns (rest_framework.W001) about a `PAGE_SIZE` without a `DEFAULT_PAGINATION_CLASS`.
- **Token authentication** (DRF's authtoken): add `"juangorest.authtoken"` (or `JuangoREST.AUTHTOKEN_APP`) to `INSTALLED_APPS` and migrate, then `API(...; auth = token_auth)` (or `TokenAuthentication()`) takes `Authorization: Token <key>` (`token_auth("Bearer")`, `TokenAuthentication(keyword = "Bearer")`, for another keyword). `path("api-token-auth/", obtain_auth_token)` trades a username and password for the user's token; `get_or_create_token(user)` and `manage.jl drf_create_token alice [--reset]` make one; tokens are in the admin.
- **Versioning**: `API(...; versioning = URLPathVersioning(allowed = ["v1", "v2"]))` with `path("api/<str:version>/", api_urls(api))`, `NamespaceVersioning` (`path("v1/", api_urls(api; namespace = "v1"))`: the URL namespace), `HostNameVersioning` (`v1.example.com`), `AcceptHeaderVersioning` (`Accept: application/json; version=2.0`) or `QueryParameterVersioning` (`?version=2`). `api_version(req)` is the request's version. A version that isn't allowed gives 404, or 406 for the Accept header. `api_reverse` and hyperlinks reverse in the request's version (its namespace, URL argument or `?version=`).
- **Renderers and the browsable API**: `API(...; renderers = [JSONRenderer(), BrowsableAPIRenderer()])` gives browsers an HTML page per URL showing the answer, its headers, breadcrumbs, the viewset's extra actions, the page controls, links to log in and out (when there's a URL named `"rest_framework:login"` or `"login"`), and for each method the user may use a field-by-field HTML form (`render_form(serializer; data)`, DRF's HTMLFormRenderer) and a raw-data form (DRF's `_method`/`_content` overrides); `BrowsableAPIRenderer(template = "rest_framework/api.html")` draws it with a template of your own. `AdminRenderer()` shows lists and objects as admin-style tables, `TemplateHTMLRenderer()` renders `Response(data; template_name = "list.html")` (or its own `template_name`; errors with `404.html`/`api_exception.html`), `StaticHTMLRenderer()` sends `Response(html)` as it is. `Response(data; status, template_name, headers, content_type)` is DRF's Response. `JSONRenderer()` indents when the Accept header asks (`application/json; indent=4`); `JSONRenderer(ensure_ascii = true)` escapes non-ASCII. A renderer of your own: `APIRenderer("text/csv", "csv", (data, req) -> ...)`, or a subtype of `BaseRenderer` with `media_type`/`format` fields that defines `JuangoREST.render(r, data, accepted_media_type, renderer_context)`. Content negotiation is DRF's `DefaultContentNegotiation`: a format (`?format=json` or a suffix) narrows the renderers (404 when none has it), then the Accept header's types, most specific first (quality values aren't weighed, as DRF's), pick one (406 when nothing fits); `API(...; content_negotiation = ...)` or `DEFAULT_CONTENT_NEGOTIATION_CLASS` replaces it with a subtype of `BaseContentNegotiation` defining `select_renderer(n, req, renderers, format_suffix)` and `select_parser(n, req, parsers)`. With JSON alone, the default, every answer is JSON.
- **View decorators** (DRF's `method_decorator`): `route!(...; decorators = [v -> cache_page(v; timeout = 60), vary_on_headers("Authorization")])`, `add_viewset!(api, "samples", vs; decorators = [...])` (every route of the viewset) and `action!(...; decorators = [...])` wrap a route as Django's view decorators wrap a view, the first outermost.
- **OPTIONS**: every URL answers with DRF's `SimpleMetadata` (`name`, `description`, `renders`, `parses`, and for viewsets and generic views `actions`: the fields POST and PUT take, with each field's type, required, read_only, label, help_text, min/max length and value, digits, choices, a list's `child` and a nested serializer's `children`, shown only when the user may take that action, and for PUT may see the object). `API(...; metadata = MyMetadata())` or `DEFAULT_METADATA_CLASS` replaces it with a subtype of `BaseMetadata` defining `determine_metadata(m, req, view)`; `metadata = false` answers OPTIONS with 405, as DRF's `metadata_class = None`. 405 responses carry `Allow`.
- **Tests**: `force_authenticate!(client, user)` makes the typed API's routes and viewsets see `user` whatever their `auth` (DRF's `force_authenticate`); `force_authenticate!(client, nothing)` undoes it.
