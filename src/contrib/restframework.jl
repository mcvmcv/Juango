# REST framework: model serializers, viewsets and permissions (#314) -------------------------------------------
#
# Django REST framework's core on top of the typed API (typedapi.jl):
#
#     SampleSerializer = ModelSerializer(Sample; fields = [:id, :name, :volume, :plate, :tags, :created],
#                                        read_only = [:created], related = (; plate = :slug),
#                                        computed = (; label = s -> uppercase(s.name)))
#     ser = SampleSerializer(data = Dict("name" => "S1", ...))          # DRF's SampleSerializer(data=...)
#     is_valid(ser) ? save!(ser) : ser.errors                           # Dict("name" => ["This field is required."])
#     SampleSerializer(sample).data                                     # Dict("id" => 1, "name" => "S1", ...)
#
#     samples = ModelViewSet(Sample; serializer = SampleSerializer, permissions = [IsAuthenticatedOrReadOnly()],
#                            pagination = PageNumberPagination(page_size = 50))
#     action!(samples, "archive"; detail = true, methods = ["POST"]) do req, sample
#         sample.archived = true; save!(sample); JsonResponse(Dict("status" => "archived"))
#     end
#     api = API(title = "Lab API")
#     add_viewset!(api, "samples", samples)        # GET/POST samples, GET/PUT/PATCH/DELETE samples/{pk}, POST samples/{pk}/archive
#     urlpatterns = [path("api/", api_urls(api))]  # with the API root (api/), openapi.json and docs
#
# Validation is the model's own (full_clean: required, max_length, choices, validators, unique and
# unique_together, a foreign key's row existing), with DRF's messages for what the JSON can get wrong
# (a missing field, a null, a value of the wrong type). Errors are DRF's: 400 with {"field": ["message"]},
# and "non_field_errors" for the rest.

const NO_DATA = :__no_data__

"""
    ModelSerializer(Model; fields = nothing, exclude = [], read_only = [], write_only = [], computed = (;),
                    related = (;), nested = (;), validate = nothing)

How a model is read from and written to JSON (DRF's ModelSerializer). `fields`: the id, the concrete
fields and many-to-many fields by default. The id, non-editable fields (`auto_now`, generated) and
`computed` ones are read-only.

- `related = (; plate = :slug)`: a foreign key or many-to-many field by a field of the related model
  (DRF's SlugRelatedField, written by it too), or `:str` (shown as `string(obj)`, read-only). By default
  by primary key.
- `computed = (; label = obj -> ...)` (or `(obj, request) -> ...`): read-only values (DRF's SerializerMethodField).
- `nested = (; plate = PlateSerializer, wells = WellSerializer)`: a related object shown with its own
  serializer. On a foreign key it's read-only. On a reverse relation (a list of children) it's
  writable: rows with an `id` update that child, rows without one create one, and children left out
  are deleted.
- `validate = (attrs, instance) -> nothing`: checks across fields after the model's. Throw a
  `ValidationError` or return a Dict of errors.

Call it to bind data or an instance: `S(obj)`, `S(data = d)`, `S(obj; data = d, partial = true)`,
`S(objs; many = true)`; then `is_valid`, `.errors`, `.validated_data`, `save!(ser; extra...)` and `.data`.
"""
struct ModelSerializer
    model::Any
    fields::Vector{Symbol}
    read_only::Set{Symbol}
    write_only::Set{Symbol}
    computed::Vector{Pair{Symbol,Any}}
    related::Dict{Symbol,Any}
    nested::Dict{Symbol,Any}
    validate::Any
end
function ModelSerializer(T::Type; fields = nothing, exclude = Symbol[], read_only = Symbol[], write_only = Symbol[], computed = (;),
                         related = (;), nested = (;), validate = nothing)
    comp = Pair{Symbol,Any}[Symbol(k) => v for (k, v) in pairs(computed)]
    names = fields === nothing ?
        vcat([:id], Symbol[f.name for f in concrete_fields(T) if f.name !== :id], Symbol[f.name for f in modelmeta(concrete_model(T)).m2m],
             Symbol[k for (k, _) in pairs(nested) if findfield(modelmeta(T), Symbol(k)) === nothing], first.(comp)) :
        vcat(Symbol.(collect(fields)), first.(comp))                  # (computed values are shown whatever `fields` says)
    names = unique(filter(!in(Symbol.(exclude)), names))
    ro = Set{Symbol}(Symbol.(read_only))
    push!(ro, :id, :pk)
    for n in names
        f = findfield(modelmeta(T), n)
        f !== nothing && (!f.editable || f.generated !== nothing) && push!(ro, n)
    end
    ModelSerializer(T, names, ro, Set{Symbol}(Symbol.(write_only)), comp,
                    Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(related)), Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(nested)),
                    validate)
end
Base.show(io::IO, s::ModelSerializer) = print(io, "ModelSerializer(", nameof(s.model), ")")

"A serializer bound to an instance (or a list of them) and/or data: see `ModelSerializer`."
mutable struct BoundSerializer
    serializer::ModelSerializer
    instance::Any
    initial::Any
    partial::Bool
    many::Bool
    context::Dict{Symbol,Any}
    errs::Any                        # nothing: not validated yet
    validated::Dict{Symbol,Any}
    children::Dict{Symbol,Vector{BoundSerializer}}    # writable nested rows, validated
    items::Vector{BoundSerializer}                     # many = true with data
    exclude::Vector{Symbol}                            # (a nested child: the key to its parent)
end
(s::ModelSerializer)(instance = nothing; data = NO_DATA, partial::Bool = false, many::Bool = false, request = nothing,
                     context = Dict{Symbol,Any}()) =
    BoundSerializer(s, instance, data, partial, many, merge(Dict{Symbol,Any}(:request => request), Dict{Symbol,Any}(context)),
                    nothing, Dict{Symbol,Any}(), Dict{Symbol,Vector{BoundSerializer}}(), BoundSerializer[], Symbol[])

function Base.getproperty(b::BoundSerializer, s::Symbol)
    s === :data && return serializer_data(b)
    s === :errors && return serializer_errors(b)
    s === :validated_data && return (is_valid(b); b.many ? [i.validated for i in getfield(b, :items)] : getfield(b, :validated))
    getfield(b, s)
end
Base.propertynames(::BoundSerializer) = (:data, :errors, :validated_data, :instance, :initial, :partial, :many, :context)

# --- reading -------------------------------------------------------------------------------------------------

"The field of the serializer's model by that name (a foreign key's, a many-to-many's), or nothing."
ser_field(s::ModelSerializer, n::Symbol) = (f = findfield(modelmeta(s.model), n); f === nothing ? m2m_field(s.model, n) : f)
m2m_field(T, n) = (i = findfirst(f -> f.name === n, modelmeta(concrete_model(T)).m2m); i === nothing ? nothing : modelmeta(concrete_model(T)).m2m[i])
"A reverse relation of the model by name: (name, child model, its key to the parent), or nothing."
reverse_rel(T, n::Symbol) = (rs = reverse_relations(T); i = findfirst(r -> r[1] === n, rs); i === nothing ? nothing : rs[i])

"A related object as the serializer shows it: by primary key, a field of it (`related`), or `string(obj)`."
function related_repr(spec, o)
    o === nothing && return nothing
    spec === :str && return string(o)
    spec === nothing || spec === :pk ? to_api_json(o.pk) : to_api_json(getproperty(o, spec))
end

call_computed(f, o, ctx) = applicable(f, o, get(ctx, :request, nothing)) ? f(o, get(ctx, :request, nothing)) : f(o)

"An instance as the serializer shows it (DRF's to_representation)."
function to_representation(s::ModelSerializer, @nospecialize(o), ctx = Dict{Symbol,Any}())
    d = Dict{String,Any}()
    T = s.model
    for n in s.fields
        n in s.write_only && continue
        i = findfirst(c -> c.first === n, s.computed)
        if i !== nothing
            d[string(n)] = to_api_json(call_computed(s.computed[i].second, o, ctx))
            continue
        end
        if n in (:id, :pk)
            d[string(n)] = to_api_json(o.pk)
            continue
        end
        f = findfield(modelmeta(T), n)
        sub = get(s.nested, n, nothing)
        if f !== nothing && f.kind in (:fk, :o2o)
            r = getproperty(o, n)
            d[string(n)] = sub !== nothing ? (r === nothing ? nothing : to_representation(sub, r, ctx)) :
                           haskey(s.related, n) ? related_repr(s.related[n], r) : to_api_json(field_data(o, attname(f)))
        elseif f !== nothing
            v = field_data(o, attname(f))
            # (a decimal to its places, "4.50", as DRF's DecimalField shows it)
            d[string(n)] = f.kind === :decimal && f.decimal_places !== nothing && v isa Decimal ? string(round(v; digits = f.decimal_places)) :
                           value_to_json(f, v)
        elseif m2m_field(T, n) !== nothing || reverse_rel(T, n) !== nothing
            objs = o.pk === nothing ? Any[] : collect(fetch(getproperty(o, n)))
            d[string(n)] = sub !== nothing ? Any[to_representation(sub, x, ctx) for x in objs] :
                           Any[related_repr(get(s.related, n, :pk), x) for x in objs]
        else
            d[string(n)] = to_api_json(getproperty(o, n))           # (a property of the struct)
        end
    end
    d
end

function serializer_data(b::BoundSerializer)
    s, ctx = b.serializer, b.context
    if b.many
        items = getfield(b, :items)
        !isempty(items) && return Any[serializer_data(i) for i in items]
        b.instance === nothing && return Any[]
        return Any[to_representation(s, o, ctx) for o in (b.instance isa QuerySet ? fetch(b.instance) : b.instance)]
    end
    b.instance !== nothing && return to_representation(s, b.instance, ctx)
    # (validated but not saved: the data as it would read)
    b.errs !== nothing && isempty(b.errs) ? Dict{String,Any}(string(k) => to_api_json(v) for (k, v) in b.validated) : Dict{String,Any}()
end

# --- writing: validation -------------------------------------------------------------------------------------

"Whether a field must be given when an object is created: no default, not blank or null."
ser_required(f::Field) = !(f.blank || f.null || f.default !== NO_DEFAULT || f.db_default !== nothing)

const DRF_TYPE_MESSAGES = Dict(:int => "A valid integer is required.", :float => "A valid number is required.",
                               :decimal => "A valid number is required.", :bool => "Must be a valid boolean.",
                               :date => "Date has wrong format. Use one of these formats instead: YYYY-MM-DD.",
                               :datetime => "Datetime has wrong format. Use one of these formats instead: YYYY-MM-DDThh:mm[:ss[.uuuuuu]][+HH:MM|-HH:MM|Z].",
                               :time => "Time has wrong format. Use one of these formats instead: hh:mm[:ss[.uuuuuu]].",
                               :uuid => "Must be a valid UUID.", :duration => "Duration has wrong format. Use one of these formats instead: [DD] [HH:[MM:]]ss[.uuuuuu].")
type_message(f::Field) = f.kind in INT_KINDS ? DRF_TYPE_MESSAGES[:int] : get(DRF_TYPE_MESSAGES, f.kind, "Invalid value.")

"A JSON value for a plain model field, or a DRF message saying why it isn't one."
function decode_field_value(f::Field, x)
    k = f.kind
    if k in STRING_KINDS
        x isa AbstractString && return (String(x), nothing)
        x isa Union{Number,Bool} && !(x isa Bool) && return (string(x), nothing)       # (DRF's CharField takes numbers)
        return (nothing, "Not a valid string.")
    elseif k === :bool
        x isa Bool && return (x, nothing)
        x in (1, 0) && return (x == 1, nothing)
        x isa AbstractString && lowercase(x) in ("true", "1", "yes", "on") && return (true, nothing)
        x isa AbstractString && lowercase(x) in ("false", "0", "no", "off") && return (false, nothing)
        return (nothing, type_message(f))
    elseif k in INT_KINDS
        x isa Bool && return (nothing, type_message(f))
        x isa Integer && return (Int(x), nothing)
        x isa AbstractFloat && isinteger(x) && return (Int(x), nothing)
        x isa AbstractString && (v = tryparse(Int, strip(x))) !== nothing && return (v, nothing)
        return (nothing, type_message(f))
    elseif k === :float
        x isa Real && !(x isa Bool) && return (Float64(x), nothing)
        x isa AbstractString && (v = tryparse(Float64, strip(x))) !== nothing && return (v, nothing)
        return (nothing, type_message(f))
    elseif k === :decimal
        x isa Bool && return (nothing, type_message(f))
        v = x isa Real ? tryparse(Decimal, string(x)) : x isa AbstractString ? tryparse(Decimal, strip(x)) : nothing
        return v === nothing ? (nothing, type_message(f)) : (v, nothing)
    elseif k in (:json, :hstore, :array)
        return (x, nothing)
    end
    x isa Union{AbstractDict,AbstractVector} && return (nothing, type_message(f))
    try
        (value_from_json(f, x), nothing)
    catch
        (nothing, type_message(f))
    end
end

"A related object's key from its JSON: a primary key, or a `related` field's value looked up."
function related_key(R, spec, x)
    if spec === nothing || spec === :pk
        x isa Union{AbstractDict,AbstractVector,Bool} && return (nothing, "Incorrect type. Expected pk value, received $(json_type_name(x)).")
        v = pk_kind(R) === :uuid ? (x isa AbstractString ? tryparse(UUID, x) : nothing) :
            natural_pk(R) ? x :
            x isa Integer ? Int(x) : x isa AbstractFloat && isinteger(x) ? Int(x) : x isa AbstractString ? tryparse(Int, strip(x)) : nothing
        (v === nothing || !exists(filter(base_objects(R), Q(:pk => v)))) && return (nothing, "Invalid pk \"$(x)\" - object does not exist.")
        return (v, nothing)
    end
    spec === :str && return (nothing, "This field is read-only.")
    o = first(filter(base_objects(R), Q(spec => x)))
    o === nothing ? (nothing, "Object with $(spec)=$(x) does not exist.") : (o.pk, nothing)
end
json_type_name(x) = x isa AbstractDict ? "dict" : x isa AbstractVector ? "list" : x isa Bool ? "bool" : x isa AbstractString ? "str" : "int"

"Whether a field can be written through the serializer."
function writable(s::ModelSerializer, n::Symbol)
    (n in s.read_only || any(c -> c.first === n, s.computed)) && return false
    f = findfield(modelmeta(s.model), n)
    f !== nothing && return !(f.kind in (:fk, :o2o) && haskey(s.nested, n)) && !(get(s.related, n, nothing) === :str)
    m2m_field(s.model, n) !== nothing && return !haskey(s.nested, n) && get(s.related, n, nothing) !== :str
    reverse_rel(s.model, n) !== nothing && haskey(s.nested, n)
end

add_ser_error!(errs, n, msg) = push!(get!(errs, string(n), Any[]), msg)

"""
    is_valid(ser; raise_exception = false) -> Bool

Validate the bound data: each field from its JSON, then the model's own validation on the result, then
the serializer's `validate`. The errors are in `ser.errors`; `raise_exception = true` throws a
`ValidationError` with them instead.
"""
function is_valid(b::BoundSerializer; raise_exception::Bool = false)
    if getfield(b, :errs) === nothing
        b.errs = validate_bound!(b)
    end
    ok = b.many ? all(isempty, b.errs) : isempty(b.errs)
    ok || !raise_exception || throw(ValidationError(b.many ? Dict{Symbol,Vector{String}}() :
                                                   Dict{Symbol,Vector{String}}(Symbol(k) => String[string(x) for x in v] for (k, v) in b.errs if v isa AbstractVector)))
    ok
end
function serializer_errors(b::BoundSerializer)
    getfield(b, :errs) === nothing && throw(ArgumentError("call is_valid(serializer) before reading its errors"))
    b.errs
end

function validate_bound!(b::BoundSerializer)
    data = b.initial
    data === NO_DATA && throw(ArgumentError("is_valid needs a serializer bound with data = ..."))
    s = b.serializer
    if b.many
        data isa AbstractVector || return Any[Dict{String,Any}("non_field_errors" => Any["Expected a list of items but got type \"$(json_type_name(data))\"."])]
        b.items = BoundSerializer[s(nothing; data = d, partial = b.partial, context = b.context) for d in data]
        return Any[(is_valid(i); i.errs) for i in b.items]
    end
    data isa AbstractDict || return Dict{String,Any}("non_field_errors" => Any["Invalid data. Expected a dictionary, but got $(json_type_name(data))."])
    T = s.model
    errs = Dict{String,Any}()
    val = Dict{Symbol,Any}()
    creating = b.instance === nothing
    for n in s.fields
        writable(s, n) || continue
        n in b.exclude && continue
        key = string(n)
        f = findfield(modelmeta(T), n)
        if !haskey(data, key)
            # (missing: required on create and full update, unless the model can do without it)
            (b.partial || f === nothing || !ser_required(f)) && continue
            add_ser_error!(errs, n, "This field is required.")
            continue
        end
        x = data[key]
        if f !== nothing && f.kind in (:fk, :o2o)
            if x === nothing
                f.null ? (val[n] = nothing) : add_ser_error!(errs, n, "This field may not be null.")
                continue
            end
            v, e = related_key(related_model(f), get(s.related, n, nothing), x)
            e === nothing ? (val[n] = v) : add_ser_error!(errs, n, e)
        elseif f !== nothing
            if x === nothing
                f.null ? (val[n] = nothing) : add_ser_error!(errs, n, "This field may not be null.")
                continue
            end
            v, e = decode_field_value(f, x)
            if e !== nothing
                add_ser_error!(errs, n, e)
            elseif v isa AbstractString && isempty(v) && !f.blank
                add_ser_error!(errs, n, "This field may not be blank.")
            else
                val[n] = v
            end
        elseif (mf = m2m_field(T, n)) !== nothing
            x isa AbstractVector || (add_ser_error!(errs, n, "Expected a list of items but got type \"$(json_type_name(x))\"."); continue)
            keys_ = Any[]
            for item in x
                v, e = related_key(related_model(mf), get(s.related, n, nothing), item)
                e === nothing ? push!(keys_, v) : add_ser_error!(errs, n, e)
            end
            haskey(errs, key) || (val[n] = keys_)
        else                                                         # writable nested children
            _, M, fk = reverse_rel(T, n)
            x isa AbstractVector || (add_ser_error!(errs, n, "Expected a list of items but got type \"$(json_type_name(x))\"."); continue)
            sub = s.nested[n]
            existing = creating ? Dict{Any,Any}() : Dict{Any,Any}(string(c.pk) => c for c in fetch(getproperty(b.instance, n)))
            rows = BoundSerializer[]
            rowerrs = Any[]
            for item in x
                inst = item isa AbstractDict && haskey(item, "id") && item["id"] !== nothing ? get(existing, string(item["id"]), nothing) : nothing
                if item isa AbstractDict && haskey(item, "id") && item["id"] !== nothing && inst === nothing
                    push!(rows, sub(nothing; data = item)); push!(rowerrs, Dict{String,Any}("id" => Any["Invalid pk \"$(item["id"])\" - object does not exist."]))
                    continue
                end
                r = sub(inst; data = item, partial = b.partial && inst !== nothing, context = b.context)
                r.exclude = [fk.name]
                is_valid(r)
                push!(rows, r); push!(rowerrs, r.errs)
            end
            any(!isempty, rowerrs) && (errs[key] = rowerrs)
            b.children[n] = rows
        end
    end
    # the model's own validation, on an instance with the values set (the instance itself is put back)
    work = creating ? T() : b.instance
    plain = [(n, findfield(modelmeta(T), n)) for n in keys(val) if findfield(modelmeta(T), n) !== nothing]
    old = Dict{Symbol,Any}(attname(f) => field_data(work, attname(f)) for (_, f) in plain)
    try
        for (n, f) in plain
            setproperty!(work, attname(f), val[n])
        end
        skip = Symbol[f.name for f in all_fields(T) if !(f.name in keys(val)) && (b.partial || !creating || !(f.name in s.fields) || f.name in b.exclude)]
        append!(skip, Symbol.(keys(errs)))
        for (k, v) in full_clean(work; exclude = skip)
            k === :__all__ ? append!(get!(errs, "non_field_errors", Any[]), v) : append!(get!(errs, string(k), Any[]), v)
        end
    finally
        creating || for (a, v) in old
            setproperty!(work, a, v)
        end
    end
    if isempty(errs) && s.validate !== nothing
        r = try
            s.validate(val, b.instance)
        catch e
            e isa ValidationError || rethrow()
            e.errors
        end
        if r isa AbstractDict
            for (k, v) in r
                kk = Symbol(k) === :__all__ ? "non_field_errors" : string(k)
                append!(get!(errs, kk, Any[]), v isa AbstractVector ? v : [v])
            end
        end
    end
    b.validated = val
    errs
end

# --- writing: saving -----------------------------------------------------------------------------------------

"""
    save!(ser; attrs...) -> the instance

Create the object (a serializer bound without an instance) or update it, with the validated data and
`attrs` (DRF's `serializer.save(owner=request.user)`); many-to-many fields and writable nested
children are saved with it, in one transaction.
"""
function save!(b::BoundSerializer; attrs...)
    is_valid(b) || throw(ArgumentError("cannot save a serializer with errors; check is_valid(serializer) first"))
    if b.many
        return atomic(() -> Any[save!(i; attrs...) for i in b.items])
    end
    s = b.serializer
    T = s.model
    atomic() do
        obj = b.instance === nothing ? T() : b.instance
        for (n, v) in b.validated
            f = findfield(modelmeta(T), n)
            f === nothing && continue
            setproperty!(obj, attname(f), v)
        end
        for (k, v) in attrs
            setproperty!(obj, k, v)
        end
        save!(obj)
        for (n, v) in b.validated
            mf = m2m_field(T, n)
            mf === nothing && continue
            R = related_model(mf)
            set!(getproperty(obj, n), isempty(v) ? Any[] : collect(fetch(filter(base_objects(R), Q(:pk__in => v)))))
        end
        for (n, rows) in b.children
            _, M, fk = reverse_rel(T, n)
            kept = Set{Any}()
            for r in rows
                child = save!(r; Dict(fk.name => obj)...)
                push!(kept, child.pk)
            end
            for c in fetch(getproperty(obj, n))
                c.pk in kept || delete!(c)
            end
        end
        b.instance = obj
        obj
    end
end

# --- permissions ---------------------------------------------------------------------------------------------

"""
A permission of a viewset (DRF's permission classes): `has_permission(p, req, view)` for every request
and `has_object_permission(p, req, view, obj)` for one object (retrieve, update, delete, detail actions).
Subtype `BasePermission` and define either (both say yes by default). `view.action` is the action's name.
Built in: `AllowAny()`, `IsAuthenticated()`, `IsAdminUser()`, `IsAuthenticatedOrReadOnly()`,
`DjangoModelPermissions()` and `DjangoModelPermissionsOrAnonReadOnly()`.
"""
abstract type BasePermission end
has_permission(::BasePermission, req, view) = true
has_object_permission(::BasePermission, req, view, obj) = true
"DRF's message when it says no."
permission_message(::BasePermission) = "You do not have permission to perform this action."

struct AllowAny <: BasePermission end
struct IsAuthenticated <: BasePermission end
struct IsAdminUser <: BasePermission end
struct IsAuthenticatedOrReadOnly <: BasePermission end
struct DjangoModelPermissions <: BasePermission end
struct DjangoModelPermissionsOrAnonReadOnly <: BasePermission end

const DRF_SAFE_METHODS = ("GET", "HEAD", "OPTIONS")
"The request's user: the API's `auth`'s, else the session's."
api_user(req) = (u = get(req.meta, :api_auth, nothing); u isa AbstractUser ? u : req.user)
api_authenticated(req) = haskey(req.meta, :api_auth) || is_authenticated(req.user)

has_permission(::IsAuthenticated, req, view) = api_authenticated(req)
has_permission(::IsAdminUser, req, view) = (u = api_user(req); u isa AbstractUser && u.is_staff)
has_permission(::IsAuthenticatedOrReadOnly, req, view) = req.method in DRF_SAFE_METHODS || api_authenticated(req)
"The model permission a method needs (DRF's DjangoModelPermissions.perms_map: none to read)."
function model_perm(T, method)
    m = modelmeta(T)
    action = method == "POST" ? "add" : method in ("PUT", "PATCH") ? "change" : method == "DELETE" ? "delete" : nothing
    action === nothing ? nothing : "$(m.app).$(action)_$(lowercase(m.name))"
end
function has_permission(::DjangoModelPermissions, req, view)
    api_authenticated(req) || return false
    p = model_perm(view.viewset.model, req.method)
    p === nothing || has_perm(api_user(req), p)
end
has_permission(::DjangoModelPermissionsOrAnonReadOnly, req, view) =
    req.method in DRF_SAFE_METHODS || has_permission(DjangoModelPermissions(), req, view)

# --- viewsets ------------------------------------------------------------------------------------------------

"""
    PageNumberPagination(; page_size = 100, page_size_query_param = nothing, max_page_size = 1000)
    LimitOffsetPagination(; default_limit = 100, max_limit = 1000)

A viewset's list in pages, as DRF's: `{"count", "next", "previous", "results"}` with absolute
links. `?page=2` (and `?page_size=` when `page_size_query_param` names it), or `?limit=&offset=`.
"""
Base.@kwdef struct PageNumberPagination
    page_size::Int = 100
    page_size_query_param::Union{Nothing,String} = nothing
    max_page_size::Int = 1000
end
Base.@kwdef struct LimitOffsetPagination
    default_limit::Int = 100
    max_limit::Int = 1000
end

"A link to this list with some query parameters changed (`nothing` removes one)."
function page_link(req, changes::Pair...)
    q = Dict{String,String}(string(k) => string(v) for (k, v) in pairs(req.GET) if !(v isa AbstractVector))
    for (k, v) in changes
        v === nothing ? delete!(q, k) : (q[k] = string(v))
    end
    build_absolute_uri(req, req.path * (isempty(q) ? "" : "?" * urlencode(sort!(collect(q)))))
end
qint(req, k, default) = (v = get(req.GET, k, nothing); v isa AbstractString && (i = tryparse(Int, v)) !== nothing ? i : default)

function paginate(p::PageNumberPagination, qs, req)
    size = p.page_size_query_param === nothing ? p.page_size : clamp(qint(req, p.page_size_query_param, p.page_size), 1, p.max_page_size)
    n = count(qs)
    pages = max(1, cld(n, size))
    raw = get(req.GET, "page", "1")
    page = raw == "last" ? pages : something(tryparse(Int, string(raw)), 0)
    1 <= page <= pages || return nothing                                  # (DRF's 404 "Invalid page.")
    items = n == 0 ? Any[] : collect(fetch(qs[(page-1)*size+1:min(page * size, n)]))
    (n, items, page < pages ? page_link(req, "page" => page + 1) : nothing,
     page > 1 ? (page == 2 ? page_link(req, "page" => nothing) : page_link(req, "page" => page - 1)) : nothing)
end
function paginate(p::LimitOffsetPagination, qs, req)
    lim = clamp(qint(req, "limit", p.default_limit), 0, p.max_limit)
    off = max(0, qint(req, "offset", 0))
    n = count(qs)
    items = lim == 0 || off >= n ? Any[] : collect(fetch(qs[off+1:min(off + lim, n)]))
    (n, items, off + lim < n ? page_link(req, "limit" => lim, "offset" => off + lim) : nothing,
     off > 0 ? (off - lim <= 0 ? page_link(req, "limit" => lim, "offset" => nothing) : page_link(req, "limit" => lim, "offset" => off - lim)) : nothing)
end

struct ExtraAction
    name::String
    detail::Bool
    methods::Vector{String}
    url_path::String
    handler::Any
    permissions::Union{Nothing,Vector{Any}}
end

"""
    ModelViewSet(Model; serializer = ModelSerializer(Model), queryset = objects(Model), permissions = [AllowAny()],
                 lookup = :pk, actions = [:list, :create, :retrieve, :update, :partial_update, :destroy],
                 pagination = nothing, filter_queryset = nothing, get_serializer = nothing,
                 perform_create = nothing, perform_update = nothing, perform_destroy = nothing)
    ReadOnlyModelViewSet(Model; ...)      (list and retrieve)

A model's REST endpoints from one declaration (DRF's ModelViewSet), mounted with `add_viewset!(api,
prefix, viewset)`. `queryset` may be a function of the request (`req -> filter(Sample; owner = req.user)`);
`filter_queryset = (qs, req) -> qs` narrows lists and lookups; `get_serializer = (req, action) -> serializer`
picks one per action. `perform_create = (ser, req) -> save!(ser; owner = req.user)` (and `perform_update`,
`perform_destroy = (obj, req) -> ...`) replace the plain saves. Add more routes with `action!`.
"""
mutable struct ViewSet
    model::Any
    serializer::ModelSerializer
    queryset::Any
    permissions::Vector{Any}
    lookup::Symbol
    actions::Vector{Symbol}
    pagination::Any
    filter_queryset::Any
    get_serializer::Any
    perform_create::Any
    perform_update::Any
    perform_destroy::Any
    extra::Vector{ExtraAction}
end
function ModelViewSet(T::Type; serializer = ModelSerializer(T), queryset = nothing, permissions = Any[AllowAny()], lookup = :pk,
                      actions = [:list, :create, :retrieve, :update, :partial_update, :destroy], pagination = nothing,
                      filter_queryset = nothing, get_serializer = nothing, perform_create = nothing, perform_update = nothing,
                      perform_destroy = nothing)
    for a in actions
        a in (:list, :create, :retrieve, :update, :partial_update, :destroy) || throw(ArgumentError("ModelViewSet: unknown action :$a"))
    end
    ViewSet(T, serializer, queryset, collect(Any, permissions), Symbol(lookup), Symbol.(collect(actions)), pagination, filter_queryset,
            get_serializer, perform_create, perform_update, perform_destroy, ExtraAction[])
end
ReadOnlyModelViewSet(T::Type; kw...) = ModelViewSet(T; kw..., actions = [:list, :retrieve])
Base.show(io::IO, v::ViewSet) = print(io, "ViewSet(", nameof(v.model), ")")

"""
    action!(handler, viewset, name; detail = false, methods = ["GET"], url_path = name, permissions = nothing)

An extra route of a viewset (DRF's @action): `handler(req)` at `prefix/url_path`, or with `detail = true`
`handler(req, obj)` at `prefix/{pk}/url_path` (the object found as retrieve finds it, its object
permissions checked). It returns a response, or anything `JsonResponse` takes.
"""
function action!(handler, vs::ViewSet, name::AbstractString; detail::Bool = false, methods = ["GET"], url_path = name, permissions = nothing)
    push!(vs.extra, ExtraAction(string(name), detail, uppercase.(string.(collect(methods))), strip(string(url_path), '/'), handler,
                                permissions === nothing ? nothing : collect(Any, permissions)))
    handler
end

"What a permission check sees as the view: the viewset and the action's name."
struct ViewContext
    viewset::ViewSet
    action::Symbol
end

drf_json(x, status = 200) = JsonResponse(x; status = status)
drf_detail(msg, status) = drf_json(Dict("detail" => msg), status)

function deny(req, p, api_has_auth)
    api_authenticated(req) && return drf_detail(permission_message(p), 403)
    # not logged in: 401 when the API has an authentication scheme (DRF's WWW-Authenticate), else 403
    drf_detail("Authentication credentials were not provided.", api_has_auth ? 401 : 403)
end
function check_permissions(vs, perms, req, ctx, api_has_auth)
    for p in perms
        has_permission(p, req, ctx) || return deny(req, p, api_has_auth)
    end
    nothing
end
function check_object_permissions(vs, perms, req, ctx, obj, api_has_auth)
    for p in perms
        has_object_permission(p, req, ctx, obj) || return deny(req, p, api_has_auth)
    end
    nothing
end

function base_queryset(vs::ViewSet, req)
    qs = vs.queryset === nothing ? objects(vs.model) : vs.queryset isa Function ? vs.queryset(req) : vs.queryset
    vs.filter_queryset === nothing ? qs : vs.filter_queryset(qs, req)
end
serializer_for(vs::ViewSet, req, action) = vs.get_serializer === nothing ? vs.serializer : vs.get_serializer(req, action)
function find_object(vs::ViewSet, req, raw)
    qs = base_queryset(vs, req)
    v = if vs.lookup in (:pk, :id)
        T = vs.model
        pk_kind(T) === :uuid ? tryparse(UUID, raw) : natural_pk(T) ? raw : tryparse(Int, raw)
    else
        raw
    end
    v === nothing && return nothing
    first(filter(qs, Q(vs.lookup => v)))
end
function drf_body(req)
    isempty(req.body) && return Dict{String,Any}()
    try JSON.parse(String(copy(req.body))) catch; NO_DATA end
end

function list_view(vs, req)
    ser = serializer_for(vs, req, :list)
    qs = base_queryset(vs, req)
    ctx = Dict{Symbol,Any}(:request => req)
    vs.pagination === nothing && return drf_json(Any[to_representation(ser, o, ctx) for o in fetch(qs)])
    page = paginate(vs.pagination, qs, req)
    page === nothing && return drf_detail("Invalid page.", 404)
    n, items, next, prev = page
    drf_json(Dict{String,Any}("count" => n, "next" => next, "previous" => prev, "results" => Any[to_representation(ser, o, ctx) for o in items]))
end
function create_view(vs, req)
    d = drf_body(req)
    d === NO_DATA && return drf_detail("JSON parse error.", 400)
    ser = serializer_for(vs, req, :create)(; data = d, request = req)
    is_valid(ser) || return drf_json(ser.errors, 400)
    vs.perform_create === nothing ? save!(ser) : vs.perform_create(ser, req)
    drf_json(ser.data, 201)
end
function update_view(vs, req, obj; partial)
    d = drf_body(req)
    d === NO_DATA && return drf_detail("JSON parse error.", 400)
    ser = serializer_for(vs, req, partial ? :partial_update : :update)(obj; data = d, partial = partial, request = req)
    is_valid(ser) || return drf_json(ser.errors, 400)
    vs.perform_update === nothing ? save!(ser) : vs.perform_update(ser, req)
    drf_json(ser.data)
end
function destroy_view(vs, req, obj)
    vs.perform_destroy === nothing ? delete!(obj) : vs.perform_destroy(obj, req)
    HttpResponse(""; status = 204)
end
action_result(x) = x isa HttpResponse ? x : drf_json(to_api_json(x))

"""
    add_viewset!(api, prefix, viewset; tags = [prefix])

Mount a viewset's routes on an API (DRF's router): `prefix` (list, create), `prefix/{pk}` (retrieve,
update, partial update, destroy) and its extra actions. The API's `auth` and CSRF setting apply, the
routes are in its OpenAPI document, and the API root (`api_urls(api)`'s empty path) lists the prefixes.
"""
function add_viewset!(api::API, prefix::AbstractString, vs::ViewSet; tags = [strip(string(prefix), '/')])
    pre = "/" * strip(string(prefix), '/')
    has_auth = api.auth !== nothing && api.auth !== false
    schema = ModelSchema(vs.model; fields = [n for n in vs.serializer.fields if !(n in vs.serializer.write_only) &&
                                             (n in (:id, :pk) || findfield(modelmeta(vs.model), n) !== nothing)])
    listschema = ModelSchema(schema.model, schema.fields, true)
    tg = String[string(t) for t in tags]
    pkparam = [APIParam(:pk, String, :path, NO_ARG_DEFAULT)]
    function collection(action, perms_)
        req -> begin
            ctx = ViewContext(vs, action)
            (r = check_permissions(vs, perms_, req, ctx, has_auth)) === nothing || return r
            action === :list ? list_view(vs, req) : create_view(vs, req)
        end
    end
    function detail(action, perms_)
        (req, raw) -> begin
            ctx = ViewContext(vs, action)
            (r = check_permissions(vs, perms_, req, ctx, has_auth)) === nothing || return r
            obj = find_object(vs, req, raw)
            obj === nothing && return drf_detail("No $(modelmeta(vs.model).verbose_name) matches the given query.", 404)
            (r = check_object_permissions(vs, perms_, req, ctx, obj, has_auth)) === nothing || return r
            action === :retrieve ? drf_json(to_representation(serializer_for(vs, req, :retrieve), obj, Dict{Symbol,Any}(:request => req))) :
            action === :update ? update_view(vs, req, obj; partial = false) :
            action === :partial_update ? update_view(vs, req, obj; partial = true) : destroy_view(vs, req, obj)
        end
    end
    route(m, p, h, params, status, resp, summary) = push!(api.routes, APIRoute(m, p, h, params, status, resp, :inherit, summary, tg))
    name = modelmeta(vs.model).verbose_name
    :list in vs.actions && route("GET", pre, collection(:list, vs.permissions), APIParam[], 200, listschema, "List $(name)s")
    :create in vs.actions && route("POST", pre, collection(:create, vs.permissions), APIParam[], 201, schema, "Create a $name")
    # (extra actions before the object routes, so `prefix/total` isn't taken for an object's key)
    for ea in vs.extra
        perms_ = something(ea.permissions, vs.permissions)
        act = Symbol(ea.name)
        for m in ea.methods
            if ea.detail
                h = (req, raw) -> begin
                    ctx = ViewContext(vs, act)
                    (r = check_permissions(vs, perms_, req, ctx, has_auth)) === nothing || return r
                    obj = find_object(vs, req, raw)
                    obj === nothing && return drf_detail("No $(name) matches the given query.", 404)
                    (r = check_object_permissions(vs, perms_, req, ctx, obj, has_auth)) === nothing || return r
                    action_result(ea.handler(req, obj))
                end
                route(m, pre * "/{pk}/" * ea.url_path, h, pkparam, 200, nothing, ea.name)
            else
                h = req -> begin
                    ctx = ViewContext(vs, act)
                    (r = check_permissions(vs, perms_, req, ctx, has_auth)) === nothing || return r
                    action_result(ea.handler(req))
                end
                route(m, pre * "/" * ea.url_path, h, APIParam[], 200, nothing, ea.name)
            end
        end
    end
    :retrieve in vs.actions && route("GET", pre * "/{pk}", detail(:retrieve, vs.permissions), pkparam, 200, schema, "Get a $name")
    :update in vs.actions && route("PUT", pre * "/{pk}", detail(:update, vs.permissions), pkparam, 200, schema, "Replace a $name")
    :partial_update in vs.actions && route("PATCH", pre * "/{pk}", detail(:partial_update, vs.permissions), pkparam, 200, schema, "Change a $name")
    :destroy in vs.actions && route("DELETE", pre * "/{pk}", detail(:destroy, vs.permissions), pkparam, 204, nothing, "Delete a $name")
    push!(api_roots!(api), strip(string(prefix), '/'))
    api
end

"The prefixes of the viewsets mounted on an API, for its root view."
const API_ROOTS = IdDict{API,Vector{String}}()
api_roots!(api::API) = get!(API_ROOTS, api, String[])
