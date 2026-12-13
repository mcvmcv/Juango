# The REST API's helpers (Wagtail's wagtail.api: APIField and get_full_url; wagtail.api.v2.utils): the errors the API
# answers with, the ?fields= parser, base URLs, and the fields a model shows in the API.

"A bad query (Wagtail's `BadRequestError`): the API answers 400 with `{\"message\": msg}`."
struct BadRequestError <: Exception
    msg::String
end
Base.showerror(io::IO, e::BadRequestError) = print(io, e.msg)

"A syntax error in `?fields=` (Wagtail's `FieldsParameterParseError`, a ValueError)."
struct FieldsParameterParseError <: Exception
    msg::String
end
Base.showerror(io::IO, e::FieldsParameterParseError) = print(io, e.msg)

"""
    APIField(name; serializer = nothing, writable = false)

A field a model shows in the API (Wagtail's `APIField`), in its `api_fields`. `serializer` is a serializer field
(`ImageRenditionField("fill-300x300"; source = "feed_image")`, or one of your own: a subtype of `APISerializerField`)
that replaces the default representation of the field; `name` may then be a name of its own.
"""
struct APIField
    name::String
    serializer::Any
    writable::Bool
end
APIField(name; serializer = nothing, writable::Bool = false) = APIField(string(name), serializer, writable)
Base.show(io::IO, f::APIField) = print(io, "<APIField ", f.name, " writable=", f.writable ? "True" : "False", ">")
Base.hash(f::APIField, h::UInt) = hash(f.name, h)

"""
    api_fields(Model) -> Vector

The fields a model shows in the API (Wagtail's `Model.api_fields`): names and `APIField`s. None by default; a page
type's own (Page's fields are the endpoint's). Define it for your models:

    JuangoCMS.api_fields(::Type{BlogPage}) = Any["body", APIField("feed_image"), "carousel_items"]

A name may be a field, a child relation, tags, a many-to-many or reverse relation, or a computed attribute
(`Juango.tattr(obj::M, ::Val{:name})`).
"""
api_fields(@nospecialize(T::Type)) = Any[]
# (Wagtail's AbstractFormField.api_fields)
api_fields(@nospecialize(T::Type{<:AbstractFormField})) =
    Any[APIField("clean_name"), APIField("label"), APIField("field_type"), APIField("help_text"), APIField("required"), APIField("choices"),
        APIField("default_value")]
"`api_meta_fields(Model)`: fields shown in an item's `meta` (Wagtail's `Model.api_meta_fields`). None by default."
api_meta_fields(@nospecialize(T::Type)) = Any[]

as_api_field(f) = f isa APIField ? f : APIField(string(f))

"""
    get_fields_for_model(Model; db_fields_only = false) -> Vector{APIField}

The model's `api_fields` as `APIField`s (Wagtail's `APIField.get_fields_for_model`); with `db_fields_only`, only
those that are fields of the model (relations by their accessor too).
"""
Base.@nospecializeinfer function get_fields_for_model(@nospecialize(T::Type); db_fields_only::Bool = false)
    out = APIField[]
    for f in api_fields(T)
        af = as_api_field(f)
        db_fields_only && api_model_field(T, af.name) === nothing && continue
        push!(out, af)
    end
    out
end
"The `APIField`s of `api_fields(Model)` that are writable (Wagtail's `APIField.get_writable_fields_for_model`)."
get_writable_fields_for_model(@nospecialize(T::Type)) = APIField[f for f in api_fields(T) if f isa APIField && f.writable]

"""
What `name` is on the model (Wagtail's `get_model_field`): `(:field, Field)`, `(:child, ChildRelation)`, `(:reverse,
(related model, field))` for another reverse relation by its accessor, `(:m2m, Field)`, `(:tags, Field)` for a
TaggableManager (a GenericRelation to tagged items), or `nothing`.
"""
Base.@nospecializeinfer function api_model_field(@nospecialize(T::Type), name::AbstractString)
    s = Symbol(name)
    f = Juango.findfield(modelmeta(T), s)
    if f !== nothing
        f.kind === :m2m && return (:m2m, f)
        return (:field, f)
    end
    # (the automatic primary key isn't one of the model's fields)
    s === :id && !Juango.is_composite(T) && return (:pk, Juango.pk_kind(T))
    for r in child_relations(T)
        r.name === s && return (:child, r)
    end
    for (rn, M, rf) in Juango.reverse_relations(T)
        rn === s && return (:reverse, (M, rf))
    end
    for g in Juango.generic_relations(T)
        g.name === s && return (:tags, g)
    end
    nothing
end

# --- ?fields= -----------------------------------------------------------------------------------------------------

"""
    parse_fields_parameter(s) -> Vector{Tuple{String,Bool,Union{Nothing,Vector}}}

Parse `?fields=` (Wagtail's): each top-level field as `(name, negated, subfields or nothing)`. `"foo,-bar,baz(a,b)"`
is `[("foo", false, nothing), ("bar", true, nothing), ("baz", false, [("a", false, nothing), ("b", false, nothing)])]`;
`*` (all fields) and `_` (none) may come first. Throws `FieldsParameterParseError` with Wagtail's messages.
"""
function parse_fields_parameter(fields_str::AbstractString)
    chars = collect(String(fields_str))
    n = length(chars)
    pos = Ref(1)                                         # (the next character; positions in messages count from 0)
    perr(msg) = throw(FieldsParameterParseError(msg))
    function parse_ident()
        first_char, negated, ident = true, false, ""
        while pos[] <= n
            c = chars[pos[]]
            if c in ('(', ')', ',')
                isempty(ident) && perr("unexpected char '$c' at position $(pos[] - 1)")
                ident in ("*", "_") && c == '(' && perr("unexpected char '$c' at position $(pos[] - 1)")
                return ident, negated
            elseif c == '-'
                first_char || perr("unexpected char '$c' at position $(pos[] - 1)")
                negated = true
            elseif c in ('*', '_')
                !isempty(ident) && c == '*' && perr("unexpected char '$c' at position $(pos[] - 1)")
                ident *= c
            elseif isletter(c) || isdigit(c) || c == '_'
                ident == "*" && perr("unexpected char '$c' at position $(pos[] - 1)")
                ident *= c
            elseif isspace(c)
                perr("unexpected whitespace at position $(pos[] - 1)")
            else
                perr("unexpected char '$c' at position $(pos[] - 1)")
            end
            first_char = false
            pos[] += 1
        end
        ident, negated
    end
    function parse_fields(expect_close::Bool)
        first_ident, is_first = nothing, true
        fields = Tuple{String,Bool,Any}[]
        while pos[] <= n
            sub = nothing
            ident, negated = parse_ident()
            if ident in ("*", "_")
                is_first || perr("'$ident' must be in the first position")
                negated && perr("'$ident' cannot be negated")
            end
            if pos[] <= n && chars[pos[]] == '('
                negated && perr("unexpected char '(' at position $(pos[] - 1)")
                pos[] += 1
                sub = parse_fields(true)
            end
            if is_first
                first_ident = ident
            else
                first_ident == "_" && negated && perr("negated fields with '_' doesn't make sense")
                first_ident == "*" && !negated && (sub === nothing || isempty(sub)) && perr("additional fields with '*' doesn't make sense")
            end
            push!(fields, (ident, negated, sub))
            if pos[] <= n && chars[pos[]] == ')'
                expect_close || perr("unexpected char ')' at position $(pos[] - 1)")
                pos[] += 1
                return fields
            end
            if pos[] <= n && chars[pos[]] == ','
                pos[] += 1
                (pos[] > n || chars[pos[]] == ',') && perr("unexpected char ',' at position $(pos[] - 1)")
            end
            is_first = false
        end
        expect_close && perr("unexpected end of input (did you miss out a close bracket?)")
        fields
    end
    parse_fields(false)
end

"""
    parse_boolean(s) -> Bool

`\"true\"`/`\"1\"` and `\"false\"`/`\"0\"` (Wagtail's); anything else throws an `ArgumentError` with Wagtail's message.
"""
function parse_boolean(value)
    value in ("true", "1") && return true
    value in ("false", "0") && return false
    throw(ArgumentError("expected 'true' or 'false', got '$value'"))
end

# --- URLs ---------------------------------------------------------------------------------------------------------

"""
    get_base_url(req = nothing) -> String or nothing

The scheme and host the API's URLs start with (Wagtail's `get_base_url`): `WAGTAILAPI_BASE_URL`, else the root URL of
the request's site; nothing without either. A setting may be a string, bytes or anything `string` gives a URL of.
"""
function get_base_url(req = nothing)
    base_url = get(settings, :WAGTAILAPI_BASE_URL, nothing)
    if base_url === nothing && req !== nothing
        site = find_site(req)
        site === nothing || (base_url = site_root_url(site))
    end
    base_url === nothing && return nothing
    s = base_url isa AbstractVector{UInt8} ? String(copy(base_url)) : string(base_url)
    isempty(s) && return nothing
    m = match(r"^([A-Za-z][A-Za-z0-9+.\-]*)://([^/?#]*)", s)
    m === nothing ? nothing : m[1] * "://" * m[2]
end

"`get_full_url(req, path)`: the path with the base URL in front (Wagtail's); a URL with a scheme as it is."
function get_full_url(req, path::AbstractString)
    (startswith(path, "http://") || startswith(path, "https://")) && return String(path)
    something(get_base_url(req), "") * path
end

# --- models -------------------------------------------------------------------------------------------------------

"Whether model `T` is `M` or inherits from it (Python's issubclass on models: Julia subtypes and multi-table children)."
Base.@nospecializeinfer function model_issubclass(@nospecialize(T::Type), @nospecialize(M::Type))
    (T === M || T <: M) && return true
    P = modelmeta(T).parent
    P === nothing ? false : model_issubclass(P, M)
end

"""
The page types `?type=` names (Wagtail's `page_models_from_string`): `\"app.Model\"`, comma-separated. Throws an
`ArgumentError` for a model that doesn't exist or isn't a page type.
"""
function page_models_from_string(s::AbstractString)
    out = Any[]
    for sub in split(s, ",")
        T = try
            Juango.get_model(String(sub))
        catch e
            e isa ImproperlyConfigured || rethrow()
            throw(ArgumentError("no model '$sub'"))
        end
        is_page_model(T) || throw(ArgumentError("Model is not a page"))
        push!(out, T)
    end
    out
end

"""
    get_restricted_collection_ids(req) -> Set

The collections the request may not see (Wagtail's): those of the view restrictions it doesn't pass, and below them.
"""
function get_restricted_collection_ids(req)
    roots = Set{Any}(r.collection_id for r in objects(CollectionViewRestriction) if !accept_request(r, req))
    isempty(roots) && return Set{Any}()
    q = nothing
    for p in values_list(filter(objects(Collection); id__in = collect(roots)), :path; flat = true)
        qq = Q(path__startswith = p)
        q = q === nothing ? qq : q | qq
    end
    Set{Any}(values_list(filter(objects(Collection), q), :id; flat = true))
end
