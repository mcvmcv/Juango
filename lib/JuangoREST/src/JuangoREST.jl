"""
    using Juango, JuangoREST

APIs for Juango: the typed API (`API`, `route!`, `api_urls`, OpenAPI and its docs page), and on it Django
REST framework's model serializers, viewsets, permissions, pagination, throttling, versioning,
renderers and token authentication (`"juangorest.authtoken"` in INSTALLED_APPS).
"""
module JuangoREST

using Juango
import Juango: @model, AbstractUser, Admin, get_serializer,   # (get_serializer: views' methods join Juango's function of that name)
               App, CharField, CommandError, CsrfFailure, DateTimeField, Decimal, Field, FilterSet,
               Http404, HttpResponse, INT_KINDS, get_queryset, JsonResponse, NO_DEFAULT, OneToOneField, PermissionDenied, Q, QueryDict, QuerySet,
               Request, STRING_KINDS, USER_MODEL, ValidationError, all_fields, arg, atomic, attname, authenticate, base_objects,
               build_absolute_uri, cache_get, cache_set, check_csrf, client_ip, cmd_stdout, concrete_fields, concrete_model, create,
               csrf_exempt, delete, distinct, escape_html, exclude, exists, extra, fetch, field_data, findfield, full_clean, model_errors,
               get_csrf_token, get_user_model, getheader, getlist, has_perm, has_perms, header, include_urls, is_authenticated, is_installed,
               is_valid, lookup, model_of, modelmeta, ms, natural_pk, num, objects, order_by, page, patch, patch_vary!, path, pk_kind,
               pk_value, post, prefix, put, query_param, raw, register_command!, related_model, render, request, require_app,
               reverse_relations, root, save!, set!, setheader!, take_string!, urlencode, username_field, validate, value_from_json, render_form,
               value_to_json
using Base64, Dates, JSON, Random, UUIDs
using PrecompileTools: @setup_workload, @compile_workload

export API, route!, add_router!, api_urls, ModelSchema, openapi_schema, paginate_api, api_key_auth, bearer_auth, session_auth,
       ModelSerializer, ModelViewSet, ReadOnlyModelViewSet, add_viewset!, action!, BasePermission, AllowAny, IsAuthenticated,
       IsAdminUser, IsAuthenticatedOrReadOnly, DjangoModelPermissions, DjangoModelPermissionsOrAnonReadOnly, has_permission,
       has_object_permission, PageNumberPagination, LimitOffsetPagination, CursorPagination, APIException, BaseThrottle,
       AnonRateThrottle, UserRateThrottle, ScopedRateThrottle, throttle_wait, AuthToken, get_or_create_token, token_auth,
       obtain_auth_token, URLPathVersioning, AcceptHeaderVersioning, QueryParameterVersioning, api_version, APIRenderer,
       JSONRenderer, BrowsableAPIRenderer, BaseAuthentication, SessionAuthentication, BasicAuthentication, TokenAuthentication,
       AuthenticationFailed, authenticate_request, authenticate_header, request_auth, api_setting, exception_handler,
       ParseError, NotAuthenticated, NotFound, MethodNotAllowed, NotAcceptable, UnsupportedMediaType, Throttled, server_error,
       bad_request, BaseParser, JSONParser, FormParser, MultiPartParser, parser_media_type, parse_request, RemoteUserAuthentication,
       DjangoObjectPermissions, Serializer, serializers, CurrentUserDefault, CreateOnlyDefault, get_codes, get_full_details,
       ViewSet, GenericViewSet, GenericAPIView, ListAPIView, CreateAPIView, ListCreateAPIView, RetrieveAPIView, UpdateAPIView,
       DestroyAPIView, RetrieveUpdateAPIView, RetrieveDestroyAPIView, RetrieveUpdateDestroyAPIView, get_object, get_queryset,
       filter_queryset, get_serializer, paginate_queryset, get_paginated_response, request_data, query_params, current_view,
       format_suffix_patterns, HyperlinkedModelSerializer, NamespaceVersioning, HostNameVersioning, api_reverse, reverse_action,
       BasePagination, PageLink, PAGE_BREAK, get_paginated_response_schema, get_html_context, to_html, get_next_link,
       get_previous_link, get_ordering, get_page_size, get_limit, get_offset, view_pagination, BaseRenderer, renderer_media_type,
       renderer_format, renderer_charset, TemplateHTMLRenderer, StaticHTMLRenderer, AdminRenderer, Response, render_form,
       BaseContentNegotiation, DefaultContentNegotiation, select_renderer, select_parser, FileUploadParser, get_filename,
       BaseMetadata, SimpleMetadata, determine_metadata, get_serializer_info, get_field_info, AutoSchema, SchemaGenerator, get_schema,
       get_schema_operation_parameters, openapi_yaml, BaseFilterBackend, SearchFilter, DjangoFilterBackend, filters,
       APIClient, APIRequestFactory, MultiPartRenderer, credentials!

include("typedapi.jl")
include("restframework.jl")
include("serializers.jl")
include("serializersmodule.jl")
include("schemas.jl")
include("apisettings.jl")
include("testing.jl")
include("precompile.jl")

# (its App and the AuthToken model, registered again at load: see Juango.register_package!; AuthToken is in use,
# with a table and a cascade from users, only while "authtoken" is installed, as Django's)
function __init__()
    Juango.register_package!(@__MODULE__)
    push!(Juango.INSTALL_GATED_LABELS, "authtoken")
    Juango.register_check!(rest_pagination_check; tags = [:compatibility])
    register_generateschema()
end

end # module
