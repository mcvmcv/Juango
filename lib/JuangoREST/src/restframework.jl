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

"A serializer: a `ModelSerializer` or a plain `Serializer` (DRF's BaseSerializer)."
abstract type BaseSerializer end

"""
    ModelSerializer(Model; fields = nothing, exclude = [], read_only = [], write_only = [], computed = (;),
                    related = (;), querysets = (;), nested = (;), validate = nothing, use_url = nothing,
                    extra_kwargs = (;), depth = 0, declared fields and hooks...)

How a model is read from and written to JSON (DRF's ModelSerializer). `fields` or `exclude` is required,
as DRF's: `fields = :__all__` (or `exclude`) is the id, the concrete fields and many-to-many fields (less
`exclude`'s), every one of them writable, a password hash and `is_superuser` included. The id, non-editable
fields (`auto_now`, generated) and `computed` ones are read-only.

- `related = (; plate = :slug)`: a foreign key or many-to-many field by a field of the related model
  (DRF's SlugRelatedField, written by it too), or `:str` (shown as `string(obj)`, read-only). By default
  by primary key.
- `querysets = (; plate = filter(Plate; archived = false), tags = req -> filter(Tag; owner = req.user))`:
  the rows a foreign key or many-to-many field may be written with (DRF's `queryset` argument; a function
  takes the request, `nothing` without one, as DRF's `get_queryset`). Others are "does not exist". By default
  any row of the related model.
- `computed = (; label = obj -> ...)` (or `(obj, request) -> ...`): read-only values (DRF's SerializerMethodField).
- `nested = (; plate = PlateSerializer, wells = WellSerializer)`: a related object shown with its own
  serializer. On a foreign key it's read-only. On a reverse relation (a list of children) it's
  writable: rows with an `id` update that child, rows without one create one, and children left out
  are deleted.
- `validate = (attrs, instance) -> nothing`: checks across fields after the model's. Throw a
  `ValidationError` or return a Dict of errors.
- `extra_kwargs = (; name = (; min_length = 3, error_messages = Dict("blank" => "Name it.")), plate = (; required = false))`:
  options for the fields made from the model (DRF's Meta.extra_kwargs): `read_only`, `write_only`, `required`, `default`,
  `allow_null`, `allow_blank`, `trim_whitespace` (text is trimmed by default, as DRF's CharField), `max_length`,
  `min_length`, `max_value`, `min_value`, `validators` (more of them), `error_messages` (by code: `required`, `null`,
  `blank`, `invalid`, `max_length`, ...), `label`, `help_text`, `queryset` (as `querysets`). `read_only_fields = [...]`
  is DRF's Meta.read_only_fields.
- Declared fields, as a plain `Serializer`'s (keyword arguments whose values are `serializers` fields or serializers):
  `renamed = serializers.CharField(source = "name")`, `owner = serializers.HiddenField(default = CurrentUserDefault())`,
  `plate_name = serializers.CharField(source = "plate.name", read_only = true)`, `samples = SampleSerializer(many = true,
  read_only = true)`. One with a model field as its source writes it (and the model's validation of it reports under the
  declared name); a HiddenField's value is saved and checked by unique_together as the others. `fields` must name them,
  as DRF's; `:__all__` adds them.
- `depth = 1`: foreign keys and many-to-many fields shown as nested objects (all of the related model's fields, to
  `depth` levels), read-only, as DRF's.
- Hooks, by DRF's method names: `validate_<field> = value -> value` (a field's own check: return the value to keep, or
  throw `ValidationError`; a foreign key's value is the object), `get_<field> = obj -> ...` (a `SerializerMethodField`),
  `validators = [attrs -> ...]`, `to_internal_value = (attrs, data) -> attrs`, `to_representation = (data, obj) -> data`,
  `create = attrs -> obj` and `update = (instance, attrs) -> obj` (instead of the plain save; `attrs` has the related
  objects and `save!`'s extras), `list_create`/`list_update` for `many = true`. Each may take the bound serializer as a
  last argument (`.context`, `.instance`).
- File and image fields take an upload (`UploadedFile`, from a multipart request), stored when the object is
  saved (an image checked and its `width_field`/`height_field` filled in), and are shown as the file's URL,
  absolute with a request (DRF's FileField and ImageField), `null` without a file. `use_url = false` (or the
  `UPLOADED_FILES_USE_URL = false` setting) shows the stored name instead.

Call it to bind data or an instance: `S(obj)`, `S(data = d)`, `S(obj; data = d, partial = true)`,
`S(objs; many = true)`; then `is_valid`, `.errors`, `.validated_data` (foreign keys and many-to-many fields as the
related objects), `save!(ser; extra...)` and `.data`. `S(obj; fields = [:id, :name])` narrows the fields for one use
(DRF's dynamic fields). With `many = true`, saving updates only through a `list_update` hook, as DRF's ListSerializer.
"""
struct ModelSerializer <: BaseSerializer
    model::Any
    fields::Vector{Symbol}
    read_only::Set{Symbol}
    write_only::Set{Symbol}
    computed::Vector{Pair{Symbol,Any}}
    related::Dict{Symbol,Any}
    nested::Dict{Symbol,Any}
    validate::Any
    querysets::Dict{Symbol,Any}
    use_url::Union{Nothing,Bool}
    declared::Dict{Symbol,Any}        # declared fields (SerializerFields)
    built::Dict{Symbol,Any}           # the model's fields as SerializerFields, extra_kwargs applied
    hooks::Dict{Symbol,Any}           # validate_<field>, get_<field>, create, update, ...
    depth::Int
end
function ModelSerializer(T::Type; fields = nothing, exclude = Symbol[], read_only = Symbol[], write_only = Symbol[], computed = (;),
                         related = (;), nested = (;), validate = nothing, querysets = (;), use_url = nothing, extra_kwargs = (;),
                         depth::Integer = 0, read_only_fields = Symbol[], kw...)
    comp = Pair{Symbol,Any}[Symbol(k) => v for (k, v) in pairs(computed)]
    depth < 0 && throw(ArgumentError("'depth' may not be negative."))
    depth > 10 && throw(ArgumentError("'depth' may not be greater than 10."))
    decl_names = Symbol[]
    decl = Dict{Symbol,Any}()
    hooks = Dict{Symbol,Any}()
    for (k, v) in pairs(kw)
        d = as_declared(v)
        if d !== nothing
            push!(decl_names, k); decl[k] = d
        elseif k in SERIALIZER_HOOKS || startswith(string(k), "validate_") || startswith(string(k), "get_")
            hooks[k] = v
        elseif k === :component_name
            hooks[k] = string(v)
        else
            throw(ArgumentError("ModelSerializer($(nameof(T))): $k = $(repr(v)) is neither an option, a declared field " *
                                "(serializers.CharField(...) and the others, or a serializer to nest) nor a hook"))
        end
    end
    for k in decl_names
        Symbol(k) in Symbol.(exclude) && throw(ArgumentError(
            "Cannot both declare the field '$k' and include it in the ModelSerializer($(nameof(T))) 'exclude' option. Remove the field."))
    end
    fields === nothing && isempty(exclude) && throw(ArgumentError(
        "Creating a ModelSerializer without either the `fields` or the `exclude` option is disallowed (DRF's): " *
        "ModelSerializer($(nameof(T))) would show and accept every field. Name them with fields = [...], or exclude = [...]; " *
        "fields = :__all__ for all of them."))
    fields in (:__all__, "__all__") && (fields = nothing)
    names = fields === nothing ?
        vcat([:id], Symbol[f.name for f in concrete_fields(T) if f.name !== :id], Symbol[f.name for f in modelmeta(concrete_model(T)).m2m],
             Symbol[k for (k, _) in pairs(nested) if findfield(modelmeta(T), Symbol(k)) === nothing], decl_names, first.(comp)) :
        vcat(Symbol.(collect(fields)), first.(comp))                  # (computed values are shown whatever `fields` says)
    if fields !== nothing
        for k in decl_names
            k in names || throw(ArgumentError("The field '$k' was declared on serializer ModelSerializer($(nameof(T))), but has not been " *
                                              "included in the 'fields' option."))
        end
    end
    names = unique(filter(!in(Symbol.(exclude)), names))
    extra = Dict{Symbol,Dict{Symbol,Any}}(Symbol(k) => Dict{Symbol,Any}(Symbol(kk) => vv for (kk, vv) in pairs(v)) for (k, v) in pairs(extra_kwargs))
    ro = Set{Symbol}(Symbol.(read_only))
    union!(ro, Symbol.(read_only_fields))
    push!(ro, :id, :pk)
    wo = Set{Symbol}(Symbol.(write_only))
    nest = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(nested))
    rel = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(related))
    for n in names
        haskey(decl, n) && continue
        f = findfield(modelmeta(T), n)
        f !== nothing && (!f.editable || f.generated !== nothing) && push!(ro, n)
        ex = get(extra, n, nothing)
        if ex !== nothing
            get(ex, :read_only, false) === true && push!(ro, n)
            get(ex, :read_only, nothing) === false && n in (:id, :pk) && delete!(ro, n)
            get(ex, :write_only, false) === true && push!(wo, n)
        end
        # (depth: a relation shown as its object, all of its fields, read-only)
        if depth > 0 && !haskey(nest, n) && !haskey(rel, n) && ((f !== nothing && f.kind in (:fk, :o2o)) || m2m_field(T, n) !== nothing)
            R = related_model(f !== nothing ? f : m2m_field(T, n))
            nest[n] = ModelSerializer(R; fields = :__all__, depth = depth - 1)
            push!(ro, n)
        end
    end
    qsets = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(querysets))
    for (n, ex) in extra
        haskey(ex, :queryset) && (qsets[n] = ex[:queryset])
    end
    for n in keys(qsets)
        f = findfield(modelmeta(T), n)
        f !== nothing && f.kind in (:fk, :o2o) || m2m_field(T, n) !== nothing || throw(ArgumentError(
            "ModelSerializer($(nameof(T))): querysets names $n, which isn't a foreign key or many-to-many field"))
    end
    # (extra_kwargs' `source`: a field named apart from the model field it reads and writes, as a declared field)
    for n in names
        ex = get(extra, n, nothing)
        (ex === nothing || !haskey(ex, :source) || haskey(decl, n)) && continue
        src = Symbol(ex[:source])
        mf = findfield(modelmeta(T), src)
        mm = mf === nothing ? m2m_field(T, src) : nothing
        (mf === nothing && mm === nothing) && throw(ArgumentError(
            "ModelSerializer($(nameof(T))): extra_kwargs gives $n the source \"$src\", which isn't a field of the model " *
            "(declare a field for anything else: $n = serializers.ReadOnlyField(source = \"$src\"))"))
        if mm !== nothing || mf.kind in (:fk, :o2o)
            # (a relation: DRF's build_relational_field, a PrimaryKeyRelatedField by the related model's objects)
            rf = something(mf, mm)
            rdo = get(ex, :read_only, false) === true || (mf !== nothing && !mf.editable)
            d = serializers.PrimaryKeyRelatedField(; queryset = rdo ? nothing : get(ex, :queryset, objects(related_model(rf))),
                                                   many = mm !== nothing, read_only = rdo, write_only = get(ex, :write_only, false) === true,
                                                   allow_null = get(ex, :allow_null, mm === nothing && rf.null),
                                                   required = !rdo && get(ex, :required, mm === nothing ? ser_required(rf) : !rf.blank),
                                                   source = string(src),
                                                   (k => v for (k, v) in ex if k in (:label, :help_text, :error_messages, :validators, :default))...)
            decl[n] = d
            delete!(ro, n); delete!(wo, n)
            continue
        end
        d = build_model_field(mf, ex)
        d.source = string(src)
        get(ex, :read_only, false) === true && (d.read_only = true; d.required = false)
        get(ex, :write_only, false) === true && (d.write_only = true)
        (!mf.editable || mf.generated !== nothing) && (d.read_only = true; d.required = false)
        decl[n] = d
        delete!(ro, n); delete!(wo, n)
    end
    built = Dict{Symbol,Any}()
    for n in names
        haskey(decl, n) && continue
        f = findfield(modelmeta(T), n)
        f === nothing && (f = m2m_field(T, n))
        f === nothing || (built[n] = build_model_field(f, get(extra, n, Dict{Symbol,Any}())))
    end
    # (a SerializerMethodField's method: its own, else the serializer's get_<field>)
    for (n, d) in collect(decl)
        d.kind === :method && get(d.opts, :method, nothing) === nothing && haskey(hooks, Symbol("get_", n)) || continue
        d2 = deepcopy_field(d); d2.opts[:method] = hooks[Symbol("get_", n)]
        decl[n] = d2
    end
    ModelSerializer(T, names, ro, wo, comp, rel, nest, validate, qsets, use_url, decl, built, hooks, Int(depth))
end
"A narrower copy of a serializer: only the fields named (DRF's dynamic fields)."
narrowed(s::ModelSerializer, keep) = (k = Set{Symbol}(Symbol.(keep));
    ModelSerializer(s.model, filter(in(k), s.fields), s.read_only, s.write_only, filter(c -> c.first in k, s.computed), s.related, s.nested,
                    s.validate, s.querysets, s.use_url, s.declared, s.built, s.hooks, s.depth))
Base.show(io::IO, s::ModelSerializer) = print(io, "ModelSerializer(", nameof(s.model), ")")

"""
    HyperlinkedModelSerializer(Model; fields = nothing, exclude = [], extra_kwargs = (;), url_field_name = <URL_FIELD_NAME>, ...)

DRF's HyperlinkedModelSerializer: a `ModelSerializer` whose relations are hyperlinks. The object's own URL is the `url`
field (the `URL_FIELD_NAME` setting, or `url_field_name`), a `serializers.HyperlinkedIdentityField` reversing
`"<model>-detail"` (the model's name in lower case: a viewset's route name; see `add_viewset!`), and its foreign keys,
one-to-one and many-to-many fields (and reverse relations it names) are `serializers.HyperlinkedRelatedField`s to
`"<related model>-detail"`, written by URL. `fields = :__all__` (or `exclude`) is the url, the model's fields less the
primary key, and its many-to-many fields. `extra_kwargs = (; url = (; view_name = "sample-api", lookup_field = "slug"),
plate = (; view_name = ..., lookup_field = ...))` changes them; anything else is `ModelSerializer`'s. A request in the
serializer's context (a viewset's) makes the URLs absolute.
"""
function HyperlinkedModelSerializer(T::Type; fields = nothing, exclude = Symbol[], extra_kwargs = (;), url_field_name = nothing,
                                    depth::Integer = 0, nested = (;), related = (;), kw...)
    url = Symbol(something(url_field_name, api_setting(:URL_FIELD_NAME)))
    mname = lowercase(string(nameof(T)))
    ex = Dict{Symbol,Dict{Symbol,Any}}(Symbol(k) => Dict{Symbol,Any}(Symbol(kk) => vv for (kk, vv) in pairs(v)) for (k, v) in pairs(extra_kwargs))
    fields === nothing && isempty(exclude) && throw(ArgumentError(
        "Creating a ModelSerializer without either the `fields` or the `exclude` option is disallowed (DRF's): " *
        "HyperlinkedModelSerializer($(nameof(T))) would show and accept every field. Name them with fields = [...], or exclude = [...]; " *
        "fields = :__all__ for all of them."))
    names = fields === nothing || fields in (:__all__, "__all__") ?
        vcat([url], Symbol[f.name for f in concrete_fields(T) if !(f.name in (:id, :pk)) && !f.primary_key],
             Symbol[f.name for f in modelmeta(concrete_model(T)).m2m], Symbol[Symbol(k) for k in keys(kw) if as_declared(kw[k]) !== nothing]) :
        Symbol.(collect(fields))
    names = unique!(filter(!in(Symbol.(exclude)), names))
    decl = Dict{Symbol,Any}()
    for n in names
        haskey(kw, n) && continue                                       # (declared: as it is)
        haskey(nested, n) && continue
        haskey(related, n) && continue
        o = pop!(ex, n, Dict{Symbol,Any}())
        if n === url
            decl[n] = serializers.HyperlinkedIdentityField(; view_name = get(o, :view_name, "$mname-detail"),
                                                           lookup_field = get(o, :lookup_field, "pk"),
                                                           lookup_url_kwarg = get(o, :lookup_url_kwarg, nothing))
            continue
        end
        f = findfield(modelmeta(T), n)
        mf = f === nothing ? m2m_field(T, n) : nothing
        rel = f !== nothing && f.kind in (:fk, :o2o) ? f : mf
        if rel !== nothing && depth == 0
            R = related_model(rel)
            ro = get(o, :read_only, !rel.editable)
            opts = Dict{Symbol,Any}(:view_name => get(o, :view_name, lowercase(string(nameof(R))) * "-detail"),
                                    :lookup_field => get(o, :lookup_field, "pk"), :lookup_url_kwarg => get(o, :lookup_url_kwarg, nothing),
                                    :many => mf !== nothing, :read_only => ro)
            if !ro
                opts[:queryset] = get(o, :queryset, base_objects(R))
                req = get(o, :required, mf !== nothing ? !mf.blank : ser_required(f))
                opts[:required] = req
                f === nothing || (opts[:allow_null] = get(o, :allow_null, f.null))
                mf === nothing || (opts[:allow_empty] = get(o, :allow_empty, !(!mf.blank)))
            end
            for k in (:label, :help_text, :error_messages, :validators)
                haskey(o, k) && (opts[k] = o[k])
            end
            decl[n] = serializers.HyperlinkedRelatedField(; opts...)
        elseif rel === nothing && f === nothing && (M = reverse_model(T, n)) !== nothing
            decl[n] = serializers.HyperlinkedRelatedField(; view_name = get(o, :view_name, lowercase(string(nameof(M))) * "-detail"),
                                                          lookup_field = get(o, :lookup_field, "pk"), many = true, read_only = true)
        else
            isempty(o) || (ex[n] = o)
        end
    end
    ModelSerializer(T; fields = names, extra_kwargs = NamedTuple(k => NamedTuple(v) for (k, v) in ex), depth, nested, related,
                    decl..., kw...)
end

"The model on the other side of a reverse relation of `T` named `n` (a foreign key's or a many-to-many field's), or nothing."
function reverse_model(@nospecialize(T), n::Symbol)
    rr = reverse_rel(T, n)
    rr === nothing || return rr[2]
    for M in Juango.MODEL_LIST
        Juango.model_in_use(M) || continue
        for mf in modelmeta(M).m2m
            concrete_model(related_model(mf)) === concrete_model(T) && Symbol(Juango.reverse_name(mf)) === n && return M
        end
    end
    nothing
end

"A serializer bound to an instance (or a list of them) and/or data: see `ModelSerializer` and `Serializer`."
mutable struct BoundSerializer
    serializer::BaseSerializer
    instance::Any
    initial::Any
    partial::Bool
    many::Bool
    context::Dict{Symbol,Any}
    errs::Any                        # nothing: not validated yet
    validated::Any                   # a Dict{Symbol,Any}, or what a to_internal_value hook makes of it
    children::Dict{Symbol,Vector{BoundSerializer}}    # writable nested rows, validated
    items::Vector{BoundSerializer}                     # many = true with data
    exclude::Vector{Symbol}                            # (a nested child: the key to its parent)
    opts::Dict{Symbol,Any}                             # many = true: allow_empty, max_length, min_length
end
"""
    S(instance = nothing; data, partial = false, many = false, request = nothing, context = Dict())

Bind a serializer to an instance (or a list of them) and/or data. Unbound, with a field's options (`S(many = true,
read_only = true)`, `S(required = false)`, `S(source = "plate")`), it's a nested serializer to declare as a field.
With `many = true` and data, `allow_empty = false`, `max_length` and `min_length` limit the list (DRF's ListSerializer).
`allow_null = true` takes `data = nothing` (no payload) as valid, with `validated_data` `nothing`, as DRF's (without it:
"No data provided").
"""
function (s::BaseSerializer)(instance = nothing; data = NO_DATA, partial::Bool = false, many::Bool = false, request = nothing,
                             context = Dict{Symbol,Any}(), kw...)
    if instance === nothing && data === NO_DATA && !isempty(kw)
        return nested_declaration(s, many; kw...)
    end
    kw = Dict{Symbol,Any}(pairs(kw))
    keep = pop!(kw, :fields, nothing)
    keep === nothing || (s = narrowed(s, keep))
    for k in keys(kw)
        k in (:allow_empty, :max_length, :min_length, :allow_null) || throw(ArgumentError("unknown keyword `$k` binding a serializer"))
    end
    ctx = merge(Dict{Symbol,Any}(:request => request), Dict{Symbol,Any}(context))
    request === nothing && haskey(context, :request) && (ctx[:request] = context[:request])
    BoundSerializer(s, instance, data, partial, many, ctx, nothing, Dict{Symbol,Any}(), Dict{Symbol,Vector{BoundSerializer}}(),
                    BoundSerializer[], Symbol[], kw)
end
"A bound serializer that's neither bound to an instance nor data (`S(many = true)`) declared as a nested field."
as_declared(x::BoundSerializer) = getfield(x, :instance) === nothing && getfield(x, :initial) === NO_DATA ?
    make_field(:nested; serializer = getfield(x, :serializer), many = getfield(x, :many)) : nothing

function Base.getproperty(b::BoundSerializer, s::Symbol)
    s === :data && return serializer_data(b)
    s === :errors && return serializer_errors(b)
    s === :validated_data && return (is_valid(b); null_payload(b) ? nothing : b.many ? ((getfield(b, :errs) isa AbstractDict && !(keytype(getfield(b, :errs)) <: Integer)) ? Any[] : Any[i.validated for i in getfield(b, :items)]) :
                                     getfield(b, :validated))
    getfield(b, s)
end
Base.propertynames(::BoundSerializer) = (:data, :errors, :validated_data, :instance, :initial, :partial, :many, :context)

# --- reading -------------------------------------------------------------------------------------------------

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
        df = get(s.declared, n, nothing)
        if df !== nothing
            df.write_only && continue
            v = try
                field_attribute(df, n, o, "ModelSerializer($(nameof(T)))")
            catch e
                e isa SkipFieldValue || rethrow()
                SKIP_ATTRIBUTE
            end
            v === SKIP_ATTRIBUTE && continue
            d[string(n)] = v === nothing ? nothing : to_representation(df, v, ctx)
            continue
        end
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
        elseif f !== nothing && f.kind in (:file, :image)
            d[string(n)] = file_repr(s, field_data(o, attname(f)), ctx)
        elseif f !== nothing
            d[string(n)] = field_representation(f, field_data(o, attname(f)))
        elseif m2m_field(T, n) !== nothing || reverse_rel(T, n) !== nothing
            objs = o.pk === nothing ? Any[] : collect(fetch(getproperty(o, n)))
            d[string(n)] = sub !== nothing ? Any[to_representation(sub, x, ctx) for x in objs] :
                           Any[related_repr(get(s.related, n, :pk), x) for x in objs]
        else
            d[string(n)] = to_api_json(getproperty(o, n))           # (a property of the struct)
        end
    end
    h = get(s.hooks, :to_representation, nothing)
    h === nothing ? d : h(d, o)
end
const SKIP_ATTRIBUTE = :__skip_attribute__

function serializer_data(b::BoundSerializer)
    s, ctx = b.serializer, b.context
    s isa Serializer && return plain_data(b, s)
    if b.many
        items = getfield(b, :items)
        !isempty(items) && return Any[serializer_data(i) for i in items]
        b.instance === nothing && return Any[]
        return Any[to_representation(s, o, ctx) for o in (b.instance isa QuerySet ? fetch(b.instance) : b.instance)]
    end
    b.instance !== nothing && return to_representation(s, b.instance, ctx)
    # (validated but not saved: the data as it would read)
    b.errs !== nothing && isempty(b.errs) ? Dict{String,Any}(string(k) => validated_json(v) for (k, v) in b.validated) : Dict{String,Any}()
end

"A validated value as it would read before saving: an upload by its name, related objects by their keys."
validated_json(v) = v isa UploadedFile ? v.name : v isa Model ? to_api_json(v.pk) :
                    v isa AbstractVector && any(x -> x isa Model, v) ? Any[validated_json(x) for x in v] : to_api_json(v)

"""
A plain field's value as DRF shows it: a decimal to its places (`"4.50"`, a number with COERCE_DECIMAL_TO_STRING = false),
dates, times and datetimes by the DATE_FORMAT, TIME_FORMAT and DATETIME_FORMAT settings (ISO 8601 by default, an aware
datetime in the current time zone, as DRF's).
"""
function field_representation(f::Field, v)
    v === nothing && return nothing
    k = f.kind
    if k === :decimal && v isa Decimal
        v = f.decimal_places === nothing ? v : round(v; digits = f.decimal_places)
        return api_setting(:COERCE_DECIMAL_TO_STRING) ? (f.decimal_places === nothing ? string(v) : decimal_string(v, f.decimal_places)) : Float64(v)
    elseif k === :datetime && v isa Union{DateTime,Juango.TimeZones.ZonedDateTime}
        fmt = api_setting(:DATETIME_FORMAT)
        fmt === nothing && return Juango.serial_datetime(Juango.localtime(v))
        is_iso(fmt) && return Juango.serial_datetime(Juango.localtime(v))
        return Dates.format(v isa DateTime ? v : DateTime(Juango.localtime(v)), as_dateformat(fmt))
    elseif k === :date && v isa Date
        fmt = api_setting(:DATE_FORMAT)
        return fmt === nothing || is_iso(fmt) ? string(v) : Dates.format(v, as_dateformat(fmt))
    elseif k === :time && v isa Dates.Time
        fmt = api_setting(:TIME_FORMAT)
        return fmt === nothing || is_iso(fmt) ? value_to_json(f, v) : Dates.format(v, as_dateformat(fmt))
    end
    value_to_json(f, v)
end
"A decimal with exactly `places` digits after the point (\"4.50\")."
function decimal_string(v::Decimal, places::Integer)
    t = string(v)
    places <= 0 && return t
    i = findfirst('.', t)
    i === nothing ? t * "." * "0"^places : t * "0"^max(0, places - (lastindex(t) - i))
end
is_iso(fmt) = fmt isa AbstractString && lowercase(fmt) == "iso-8601"
as_dateformat(fmt) = fmt isa Dates.DateFormat ? fmt : Dates.DateFormat(string(fmt))
"The key of errors that aren't one field's (the NON_FIELD_ERRORS_KEY setting, `non_field_errors` by default)."
non_field_key() = string(api_setting(:NON_FIELD_ERRORS_KEY))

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
        # (#392: within Int's range, else the field's error, not an InexactError's 500: {"count": 1e30})
        x isa Real && !(x isa Bool) && isfinite(x) && isinteger(x) && typemin(Int) <= x <= typemax(Int) && return (Int(x), nothing)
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
    elseif k in (:date, :datetime, :time) && x isa AbstractString
        return decode_temporal(f, x)
    end
    x isa Union{AbstractDict,AbstractVector} && return (nothing, type_message(f))
    try
        (value_from_json(f, x), nothing)
    catch
        (nothing, type_message(f))
    end
end

"""
Whether text is an ISO 8601 date, datetime or time that DRF's parsing takes (Django's parse_date, parse_datetime and
parse_time): the shape, and each part in its range (a UTC offset under 24 hours).
"""
function iso_temporal_ok(k::Symbol, x::AbstractString)
    t = strip(x)
    okdate(y, m, d) = 1 <= m <= 12 && 1 <= d <= daysinmonth(y, m)
    oktime(h, mi, se) = h < 24 && mi < 60 && se < 60
    if k === :date
        m = match(r"^(\d{4})-(\d{1,2})-(\d{1,2})$", t)
        return m !== nothing && okdate(parse(Int, m[1]), parse(Int, m[2]), parse(Int, m[3]))
    elseif k === :time
        m = match(r"^(\d{1,2}):(\d{1,2})(?::(\d{1,2})(?:[\.,]\d{1,6}\d*)?)?$", t)
        return m !== nothing && oktime(parse(Int, m[1]), parse(Int, m[2]), m[3] === nothing ? 0 : parse(Int, m[3]))
    end
    m = match(r"^(\d{4})-(\d{1,2})-(\d{1,2})[T ](\d{1,2}):(\d{1,2})(?::(\d{1,2})(?:[\.,]\d{1,6}\d*)?)?\s*(Z|[+-](\d{2})(?::?(\d{2}))?)?$", t)
    m === nothing && return false
    okdate(parse(Int, m[1]), parse(Int, m[2]), parse(Int, m[3])) &&
        oktime(parse(Int, m[4]), parse(Int, m[5]), m[6] === nothing ? 0 : parse(Int, m[6])) &&
        (m[8] === nothing || (parse(Int, m[8]) < 24 && (m[9] === nothing || parse(Int, m[9]) < 60)))
end
const ISO_HUMAN = Dict(:date => "YYYY-MM-DD", :datetime => "YYYY-MM-DDThh:mm[:ss[.uuuuuu]][+HH:MM|-HH:MM|Z]", :time => "hh:mm[:ss[.uuuuuu]]")
const TEMPORAL_INPUT_SETTING = Dict(:date => :DATE_INPUT_FORMATS, :datetime => :DATETIME_INPUT_FORMATS, :time => :TIME_INPUT_FORMATS)
"""
A date, datetime or time from its text, by the DATE_INPUT_FORMATS, DATETIME_INPUT_FORMATS or TIME_INPUT_FORMATS setting
(`"iso-8601"`, or a Dates format such as `"dd/mm/yyyy HH:MM"`), or DRF's message listing them.
"""
function decode_temporal(f::Field, x::AbstractString, fmts = api_setting(TEMPORAL_INPUT_SETTING[f.kind]))
    k = f.kind
    for fmt in fmts
        if is_iso(fmt)
            iso_temporal_ok(k, x) || continue
            v = try value_from_json(f, x) catch; nothing end
            v === nothing || return (v, nothing)
        else
            T = k === :date ? Date : k === :time ? Dates.Time : DateTime
            v = tryparse(T, strip(x), as_dateformat(fmt))
            v === nothing && continue
            iso = k === :date ? string(v) : k === :time ? Dates.format(v, "HH:MM:SS.sss") : Dates.format(v, "yyyy-mm-ddTHH:MM:SS.sss")
            r = try value_from_json(f, iso) catch; nothing end
            r === nothing || return (r, nothing)
        end
    end
    human = join([is_iso(fm) ? ISO_HUMAN[k] : string(fm isa Dates.DateFormat ? fm : fm) for fm in fmts], ", ")
    (nothing, "$(k === :datetime ? "Datetime" : k === :date ? "Date" : "Time") has wrong format. Use one of these formats instead: $human.")
end

"""
Why a value can't be a file field's upload (DRF's FileField and ImageField messages), or `nothing`. The upload is
stored when the object is saved.
"""
function upload_error(f::Field, x)
    x isa UploadedFile || return "The submitted data was not a file. Check the encoding type on the form."
    isempty(x.name) && return "No filename could be determined."
    f.max_length !== nothing && length(x.name) > f.max_length &&
        return "Ensure this filename has at most $(f.max_length) characters (it has $(length(x.name)))."
    size(x) == 0 && return "The submitted file is empty."
    f.kind === :image && Juango.image_size(read(x)) === nothing &&
        return "Upload a valid image. The file you uploaded was either not an image or a corrupted image."
    nothing
end
"A file field's value as the serializer shows it: its URL (absolute with a request), or its name with `use_url = false`."
function file_repr(s::ModelSerializer, v, ctx)
    v isa UploadedFile && return v.name
    (v === nothing || isempty(v.name)) && return nothing
    something(s.use_url, api_setting(:UPLOADED_FILES_USE_URL)) || return v.name
    u = v.url
    req = get(ctx, :request, nothing)
    req === nothing ? u : build_absolute_uri(req, u)
end

"""
A related object from its JSON: by primary key, or a `related` field's value, looked up in `qs` (the field's
`querysets` entry, else all of the related model's rows).
"""
function related_key(R, spec, x, qs = base_objects(R))
    if spec === nothing || spec === :pk
        x isa Union{AbstractDict,AbstractVector,Bool} && return (nothing, "Incorrect type. Expected pk value, received $(json_type_name(x)).")
        v = pk_kind(R) === :uuid ? (x isa AbstractString ? tryparse(UUID, x) : nothing) :
            natural_pk(R) ? x :
            x isa Integer ? Int(x) : x isa AbstractFloat && isinteger(x) ? Int(x) : x isa AbstractString ? tryparse(Int, strip(x)) : nothing
        o = v === nothing ? nothing : first(filter(qs, Q(:pk => v)))
        o === nothing && return (nothing, "Invalid pk \"$(x)\" - object does not exist.")
        return (o, nothing)
    end
    spec === :str && return (nothing, "This field is read-only.")
    x isa Union{AbstractDict,AbstractVector} && return (nothing, "Invalid value.")
    o = first(filter(qs, Q(spec => x)))
    o === nothing ? (nothing, "Object with $(spec)=$(x) does not exist.") : (o, nothing)
end
"The rows a related field may be written with: its `querysets` entry (a function of the request), else all."
function related_queryset(s::ModelSerializer, n::Symbol, R, ctx)
    q = get(s.querysets, n, nothing)
    q === nothing && return base_objects(R)
    q isa QuerySet ? q : q(get(ctx, :request, nothing))
end
json_type_name(x) = x isa AbstractDict ? "dict" : x isa AbstractVector ? "list" : x isa Bool ? "bool" : x isa AbstractString ? "str" : "int"

"Whether a field can be written through the serializer."
function writable(s::ModelSerializer, n::Symbol)
    haskey(s.declared, n) && return !s.declared[n].read_only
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
        b.errs = coded_errors(validate_bound!(b))           # (each message an ErrorDetail with its code, #580)
    end
    e = b.errs
    ok = e isa AbstractDict ? isempty(e) : all(isempty, e)
    ok || !raise_exception || throw(serializer_exception(e))
    ok
end
"""
The exception `is_valid(...; raise_exception = true)` throws: Juango's `ValidationError` when the errors are each field's
list of messages, else (nested errors, or `many = true`'s list) an `APIException(400, errors; code = "invalid")`, which
the exception handler answers with them as they are (DRF's ValidationError).
"""
function serializer_exception(e)
    if e isa AbstractDict && all(v -> v isa AbstractVector && all(x -> x isa AbstractString, v), values(e))
        nfk = non_field_key()
        # (each message keeps its code: get_codes(exception) gives them, #580)
        return ValidationError(Dict{Symbol,Vector{Any}}((k == nfk ? :__all__ : Symbol(k)) =>
                                                        Any[x isa ErrorDetail && x.code !== nothing ? Juango.coded(x.code, x.string) : string(x) for x in v] for (k, v) in e))
    end
    APIException(400, e; code = "invalid")
end
function serializer_errors(b::BoundSerializer)
    getfield(b, :errs) === nothing && throw(ArgumentError("call is_valid(serializer) before reading its errors"))
    b.errs
end

"Whether the serializer was bound with no payload (`data = nothing`) and `allow_null = true`: valid, as `nothing`."
null_payload(b::BoundSerializer) = getfield(b, :initial) === nothing && get(getfield(b, :opts), :allow_null, false) === true
function validate_bound!(b::BoundSerializer)
    data = b.initial
    data === NO_DATA && throw(ArgumentError("is_valid needs a serializer bound with data = ..."))
    # (DRF's validate_empty_values: no data with allow_null is valid, as None)
    null_payload(b) && (b.validated = nothing; return Dict{String,Any}())
    s = b.serializer
    if b.many
        o = getfield(b, :opts)
        nfk = non_field_key()
        data === nothing && return Dict{String,Any}(nfk => Any[ErrorDetail("No data provided", "null")])
        (data isa AbstractString || !(data isa Union{AbstractVector,Tuple})) &&
            return Dict{String,Any}(nfk => Any[ErrorDetail("Expected a list of items but got type \"$(json_type_name(data))\".", "not_a_list")])
        isempty(data) && !get(o, :allow_empty, true) && return Dict{String,Any}(nfk => Any[ErrorDetail("This list may not be empty.", "empty")])
        (mx = get(o, :max_length, nothing)) !== nothing && length(data) > mx &&
            return Dict{String,Any}(nfk => Any[ErrorDetail("Ensure this field has no more than $mx elements.", "max_length")])
        (mn = get(o, :min_length, nothing)) !== nothing && length(data) < mn &&
            return Dict{String,Any}(nfk => Any[ErrorDetail("Ensure this field has at least $mn elements.", "min_length")])
        b.items = BoundSerializer[s(nothing; data = d, partial = b.partial, context = b.context) for d in data]
        return list_errors(Any[(is_valid(i); i.errs) for i in b.items])
    end
    s isa Serializer && return validate_plain!(b, s)
    data === nothing && return Dict{String,Any}(non_field_key() => Any[ErrorDetail("No data provided", "null")])
    data isa AbstractDict || return Dict{String,Any}(non_field_key() => Any[ErrorDetail("Invalid data. Expected a dictionary, but got $(json_type_name(data)).", "invalid")])
    T = s.model
    errs = Dict{String,Any}()
    val = Dict{Symbol,Any}()
    errname = Dict{Symbol,Symbol}()          # a model field => the declared field that writes it (its errors go there)
    for n in s.fields
        writable(s, n) || continue
        n in b.exclude && continue
        key = string(n)
        try
            d = get(s.declared, n, nothing)
            if d !== nothing
                v = run_validation(d, field_input(d, n, data, b), b)
                h = get(s.hooks, Symbol("validate_", n), nothing)
                h === nothing || (v = call_with_serializer(h, b, v))
                set_source!(val, d, n, v)
                src = d.source === nothing ? n : (d.source == "*" || occursin('.', d.source)) ? nothing : Symbol(d.source)
                src === nothing || src === n || (errname[src] = n)
            else
                model_field_value!(b, s, n, data, val, errs)
                h = get(s.hooks, Symbol("validate_", n), nothing)
                h !== nothing && haskey(val, n) && !haskey(errs, key) && (val[n] = call_with_serializer(h, b, val[n]))
            end
        catch e
            e isa SkipFieldValue && continue
            delete!(val, n)
            if e isa InvalidValue
                errs[key] = e.detail
            elseif e isa ValidationError
                errs[key] = validation_messages(e)
            else
                rethrow()
            end
        end
    end
    if isempty(errs) && haskey(s.hooks, :to_internal_value)
        val = call_with_serializer(s.hooks[:to_internal_value], b, val, data)
    end
    # the model's own validation, on an instance with the values set (the instance itself is put back)
    creating = b.instance === nothing
    work = creating ? T() : b.instance
    plain = [(n, findfield(modelmeta(T), n)) for n in keys(val) if findfield(modelmeta(T), n) !== nothing]
    old = Dict{Symbol,Any}(attname(f) => field_data(work, attname(f)) for (_, f) in plain)
    try
        for (n, f) in plain
            setproperty!(work, attname(f), model_value(f, val[n]))
        end
        # (left out: what the data didn't give on a partial or full update, what the serializer doesn't write, and what
        # extra_kwargs made optional)
        skip = Symbol[f.name for f in all_fields(T) if !(f.name in keys(val)) && (b.partial || !creating || !(f.name in s.fields) || f.name in b.exclude ||
                                                                               (haskey(s.built, f.name) && !s.built[f.name].required && ser_required(f)))]
        append!(skip, Symbol.(keys(errs)))
        for (src, dn) in errname
            haskey(errs, string(dn)) && push!(skip, src)
        end
        # (extra_kwargs' validators replaced these fields' own: checked here without them, and not for uniqueness, as DRF's
        # UniqueValidator is one of the validators they replace)
        for (n, f) in plain
            n in skip && continue
            bf = model_built_field(s, n, errname)
            g = bf === nothing ? nothing : get(bf.opts, :model_field_unvalidated, nothing)
            g === nothing && continue
            push!(skip, n)
            v = field_data(work, attname(f))
            (v === nothing && (f.null || f.blank)) || (v isa AbstractString && isempty(v) && f.blank) && continue
            fe = Juango.validate_field(g, v)
            isempty(fe) || append!(get!(errs, string(get(errname, n, n)), Any[]), fe)
        end
        for (k, v) in model_errors(work; exclude = skip)
            k === :__all__ ? append!(get!(errs, non_field_key(), Any[]), v) : append!(get!(errs, string(get(errname, k, k)), Any[]), v)
        end
    finally
        creating || for (a, v) in old
            setproperty!(work, a, v)
        end
    end
    if isempty(errs)
        try
            for v in get(s.hooks, :validators, Any[])
                r = call_with_serializer(v, b, val)
                r isa AbstractString && throw(InvalidValue(Any[r]))
            end
        catch e
            e isa Union{InvalidValue,ValidationError} || rethrow()
            merge!(errs, serializer_error_dict(e))
        end
    end
    if isempty(errs) && s.validate !== nothing
        r = try
            applicable(s.validate, val, b.instance, b) ? s.validate(val, b.instance, b) : s.validate(val, b.instance)
        catch e
            e isa Union{ValidationError,InvalidValue} || rethrow()
            e isa InvalidValue ? serializer_error_dict(e) : e.errors
        end
        if r isa AbstractDict
            for (k, v) in r
                kk = Symbol(k) === :__all__ ? non_field_key() : string(k)
                append!(get!(errs, kk, Any[]), v isa AbstractVector ? v : [v])
            end
        end
    end
    b.validated = isempty(errs) ? val : Dict{Symbol,Any}()
    errs
end
"""
A list serializer's errors from each item's (DRF's ListSerializer): with `LIST_SERIALIZER_ERRORS_AS_DICT` (the default) a
Dict of the failing items' errors by their indexes, from 0; else the list, an empty Dict for each valid item.
"""
list_errors(errs::AbstractVector) =
    api_setting(:LIST_SERIALIZER_ERRORS_AS_DICT) ? Dict{Int,Any}(i - 1 => e for (i, e) in enumerate(errs) if !isempty(e)) : errs
"The serializer field built from model field `n` (its own, or the declared one an extra_kwargs `source` made)."
function model_built_field(s::ModelSerializer, n::Symbol, errname)
    haskey(s.built, n) && return s.built[n]
    dn = get(errname, n, nothing)
    dn === nothing ? nothing : (d = get(s.declared, dn, nothing); d isa SerializerField && d.kind === :model ? d : nothing)
end
"A validated value as the model keeps it: a related object as its key."
model_value(f::Field, v) = v isa Model && f.kind in (:fk, :o2o) ? getproperty(v, something(f.to_field, :pk)) : v

"""
One model field's value from the data into `val` (or its errors into `errs`): files, foreign keys, plain fields through
their serializer field (`extra_kwargs` applied), many-to-many fields and writable nested children.
"""
function model_field_value!(b::BoundSerializer, s::ModelSerializer, n::Symbol, data, val, errs)
    T = s.model
    key = string(n)
    f = findfield(modelmeta(T), n)
    bf = get(s.built, n, nothing)
    creating = b.instance === nothing
    x = input_value(data, key)
    if x === NO_VALUE
        # (missing: required on create and full update, unless the model can do without it)
        (b.partial || f === nothing) && return
        if bf !== nothing && !bf.required
            bf.default === NO_VALUE || (val[n] = field_default(bf, b))
            return
        end
        bf === nothing && !ser_required(f) && return
        add_ser_error!(errs, n, bf !== nothing ? field_msg(bf, "required") : ErrorDetail("This field is required.", "required"))
        return
    end
    if f !== nothing && f.kind in (:file, :image)
        # (a form's empty file input: no file, for a field that can do without one, as DRF's)
        x == "" && !(bf === nothing ? ser_required(f) : bf.required) && return
        if x === nothing
            (bf === nothing ? f.null : bf.allow_null) ? (val[n] = nothing) : add_ser_error!(errs, n, field_msg(bf, "null"))
            return
        end
        e = upload_error(f, x)
        e === nothing ? (val[n] = x) : add_ser_error!(errs, n, e)
        return
    end
    if f !== nothing && f.kind in (:fk, :o2o)
        if x === nothing
            (bf === nothing ? f.null : bf.allow_null) ? (val[n] = nothing) : add_ser_error!(errs, n, field_msg(bf, "null"))
            return
        end
        R = related_model(f)
        v, e = related_key(R, get(s.related, n, nothing), x, related_queryset(s, n, R, b.context))
        e === nothing ? (val[n] = v) : add_ser_error!(errs, n, e)
    elseif f !== nothing
        val[n] = run_validation(bf, x, b)
    elseif (mf = m2m_field(T, n)) !== nothing
        x isa AbstractVector || (add_ser_error!(errs, n, ErrorDetail("Expected a list of items but got type \"$(json_type_name(x))\".", "not_a_list")); return)
        objs = Any[]
        R = related_model(mf)
        qs = related_queryset(s, n, R, b.context)
        for item in x
            v, e = related_key(R, get(s.related, n, nothing), item, qs)
            e === nothing ? push!(objs, v) : add_ser_error!(errs, n, e)
        end
        haskey(errs, key) || (val[n] = objs)
    else                                                         # writable nested children
        _, M, fk = reverse_rel(T, n)
        x isa AbstractVector || (add_ser_error!(errs, n, ErrorDetail("Expected a list of items but got type \"$(json_type_name(x))\".", "not_a_list")); return)
        sub = s.nested[n]
        existing = creating ? Dict{Any,Any}() : Dict{Any,Any}(string(c.pk) => c for c in fetch(getproperty(b.instance, n)))
        rows = BoundSerializer[]
        rowerrs = Any[]
        for item in x
            inst = item isa AbstractDict && haskey(item, "id") && item["id"] !== nothing ? get(existing, string(item["id"]), nothing) : nothing
            if item isa AbstractDict && haskey(item, "id") && item["id"] !== nothing && inst === nothing
                push!(rows, sub(nothing; data = item)); push!(rowerrs, Dict{String,Any}("id" => Any[ErrorDetail("Invalid pk \"$(item["id"])\" - object does not exist.", "does_not_exist")]))
                continue
            end
            r = sub(inst; data = item, partial = b.partial && inst !== nothing, context = b.context)
            r.exclude = [fk.name]
            is_valid(r)
            push!(rows, r); push!(rowerrs, r.errs)
        end
        any(!isempty, rowerrs) && (errs[key] = list_errors(rowerrs))
        b.children[n] = rows
    end
    nothing
end

# --- writing: saving -----------------------------------------------------------------------------------------

"""
    save!(ser; attrs...) -> the instance

Create the object (a serializer bound without an instance) or update it, with the validated data and
`attrs` (DRF's `serializer.save(owner=request.user)`); many-to-many fields and writable nested
children are saved with it, in one transaction. The serializer's `create`/`update` hooks (`list_create`/`list_update`
with `many = true`) replace the plain save, given the validated data with `attrs` merged in.
"""
function save!(b::BoundSerializer; attrs...)
    is_valid(b) || throw(ArgumentError("cannot save a serializer with errors; check is_valid(serializer) first"))
    b.serializer isa Serializer && return save_plain!(b, b.serializer; attrs...)
    s = b.serializer
    T = s.model
    if b.many
        vals = Any[merge(getfield(i, :validated), Dict{Symbol,Any}(attrs)) for i in b.items]
        if b.instance !== nothing
            h = get(s.hooks, :list_update, nothing)
            h === nothing && throw(ArgumentError("Serializers with many=true do not support multiple update by default, only multiple create. " *
                                                 "For updates it is unclear how to deal with insertions and deletions. If you need to support " *
                                                 "multiple update, give the serializer `list_update = (instances, attrs_list) -> objs`."))
            return b.instance = atomic(() -> call_with_serializer(h, b, b.instance, vals))
        end
        h = get(s.hooks, :list_create, nothing)
        h === nothing || return b.instance = atomic(() -> call_with_serializer(h, b, vals))
        return b.instance = atomic(() -> Any[save!(i; attrs...) for i in b.items])
    end
    h = get(s.hooks, b.instance === nothing ? :create : :update, nothing)
    if h !== nothing
        vals = merge(b.validated, Dict{Symbol,Any}(attrs))
        return b.instance = atomic(() -> b.instance === nothing ? call_with_serializer(h, b, vals) : call_with_serializer(h, b, b.instance, vals))
    end
    atomic() do
        obj = b.instance === nothing ? T() : b.instance
        for (n, v) in b.validated
            f = findfield(modelmeta(T), n)
            f === nothing && continue
            setproperty!(obj, attname(f), model_value(f, v))
        end
        for (k, v) in attrs
            setproperty!(obj, k, v)
        end
        save!(obj)
        for (n, v) in b.validated
            mf = m2m_field(T, n)
            mf === nothing && continue
            set!(getproperty(obj, n), collect(Any, v))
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
`DjangoModelPermissions()`, `DjangoModelPermissionsOrAnonReadOnly()` and `DjangoObjectPermissions()`.
Combine them with `&`, `|` and `~` (DRF's operators), on instances or types: `IsAdminUser | IsAuthenticatedOrReadOnly`.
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

"DRF's perms_map: the model permissions each method needs (`%(app_label)s` and `%(model_name)s` filled in); none to read."
const DRF_PERMS_MAP = Dict{String,Vector{String}}(
    "GET" => String[], "OPTIONS" => String[], "HEAD" => String[], "POST" => ["%(app_label)s.add_%(model_name)s"],
    "PUT" => ["%(app_label)s.change_%(model_name)s"], "PATCH" => ["%(app_label)s.change_%(model_name)s"],
    "DELETE" => ["%(app_label)s.delete_%(model_name)s"])
perms_map_of(m) = Dict{String,Vector{String}}(uppercase(string(k)) => String[string(p) for p in v] for (k, v) in m)
"""
    DjangoModelPermissions(; perms_map = <DRF's>)
    DjangoModelPermissionsOrAnonReadOnly(; perms_map = <DRF's>)

DRF's DjangoModelPermissions: an authenticated user with the model permissions the method needs (`add` to POST,
`change` to PUT and PATCH, `delete` to DELETE, none to read). `perms_map` changes them, as a DRF subclass's:
`Dict("GET" => ["%(app_label)s.view_%(model_name)s"], ...)`; a method it doesn't name is 405. The
`...OrAnonReadOnly` one lets anonymous requests through where the method needs no permission.
"""
Base.@kwdef struct DjangoModelPermissions <: BasePermission
    perms_map::Dict{String,Vector{String}} = DRF_PERMS_MAP
    DjangoModelPermissions(m) = new(perms_map_of(m))
end
Base.@kwdef struct DjangoModelPermissionsOrAnonReadOnly <: BasePermission
    perms_map::Dict{String,Vector{String}} = DRF_PERMS_MAP
    DjangoModelPermissionsOrAnonReadOnly(m) = new(perms_map_of(m))
end
"""
    DjangoObjectPermissions(; perms_map = <DRF's>)

DRF's DjangoObjectPermissions: the model permissions (as `DjangoModelPermissions`), and for one object the same
permissions on that object (`has_perm(user, perm; obj)`, so with an object-permission backend such as
`ObjectPermissionBackend()`, Juango's django-guardian). Without them, a user who may read the object gets 403, and one
who may not, 404 (it isn't shown to exist). Give `perms_map` "view" permissions for GET to hide objects from readers.
"""
Base.@kwdef struct DjangoObjectPermissions <: BasePermission
    perms_map::Dict{String,Vector{String}} = DRF_PERMS_MAP
    DjangoObjectPermissions(m) = new(perms_map_of(m))
end

"""
    IsAuthenticated() & IsAdminUser()          # both
    IsAdminUser | IsAuthenticatedOrReadOnly    # either (types too, as DRF's classes)
    ~IsAuthenticated()                         # not

DRF's composed permissions (its AND, OR and NOT): `&` and `|` stop at the first operand that decides; on an object,
`|` asks each side's `has_permission` and `has_object_permission` together. A denial has the default message.
"""
struct AndPermission <: BasePermission
    op1::BasePermission
    op2::BasePermission
end
struct OrPermission <: BasePermission
    op1::BasePermission
    op2::BasePermission
end
struct NotPermission <: BasePermission
    op1::BasePermission
end
const PermissionOperand = Union{BasePermission,Type{<:BasePermission}}
Base.:&(a::PermissionOperand, b::PermissionOperand) = AndPermission(as_instance(a), as_instance(b))
Base.:|(a::PermissionOperand, b::PermissionOperand) = OrPermission(as_instance(a), as_instance(b))
Base.:~(a::PermissionOperand) = NotPermission(as_instance(a))
has_permission(p::AndPermission, req, view) = has_permission(p.op1, req, view) && has_permission(p.op2, req, view)
has_object_permission(p::AndPermission, req, view, obj) = has_object_permission(p.op1, req, view, obj) && has_object_permission(p.op2, req, view, obj)
has_permission(p::OrPermission, req, view) = has_permission(p.op1, req, view) || has_permission(p.op2, req, view)
has_object_permission(p::OrPermission, req, view, obj) =
    (has_permission(p.op1, req, view) && has_object_permission(p.op1, req, view, obj)) ||
    (has_permission(p.op2, req, view) && has_object_permission(p.op2, req, view, obj))
has_permission(p::NotPermission, req, view) = !has_permission(p.op1, req, view)
has_object_permission(p::NotPermission, req, view, obj) = !has_object_permission(p.op1, req, view, obj)

"The request's user: the one its authentication found (`req.user` after it), else the session's."
api_user(req) = (u = get(req.meta, :api_auth, nothing); u isa Juango.AbstractBaseUser ? u : req.user)
api_authenticated(req) = get(() -> haskey(req.meta, :api_auth) || is_authenticated(req.user), req.meta, :api_authenticated)

has_permission(::IsAuthenticated, req, view) = api_authenticated(req)
has_permission(::IsAdminUser, req, view) = (u = api_user(req); u isa Juango.AbstractBaseUser && Juango.user_is_staff(u))
has_permission(::IsAuthenticatedOrReadOnly, req, view) = req.method in DRF_SAFE_METHODS || api_authenticated(req)
"The model a view's model permissions are about: a viewset's; `nothing` for the API root (DRF's _ignore_model_permissions)."
function view_model(view)
    if view isa ViewContext
        vs = view.viewset
        vs.model === nothing || return vs.model
        q = vs.queryset isa Function && view.request !== nothing ? vs.queryset(view.request) : vs.queryset
        q isa QuerySet && return model_of(q)
        throw(ArgumentError("Cannot apply DjangoModelPermissions on a view that does not set `.queryset` or have a `.get_queryset()` method."))
    end
    view isa RouteContext && view.route.path == "" && return nothing
    throw(ArgumentError("Cannot apply model permissions on a view that has no model: use them on a viewset"))
end
"(DRF's get_required_permissions) The permissions a method needs on a model, by a perms_map; 405 for a method it lacks."
function required_perms(perms_map, T, method)
    haskey(perms_map, method) || throw(MethodNotAllowed(method))
    m = modelmeta(T)
    String[replace(p, "%(app_label)s" => m.app, "%(model_name)s" => lowercase(m.name)) for p in perms_map[method]]
end
"(DRF's DjangoModelPermissions.has_permission) The user has the method's model permissions."
function model_permissions_ok(perms_map, req, view; authenticated_only::Bool)
    u = api_user(req)
    u === nothing && return false
    authenticated_only && !api_authenticated(req) && return false
    T = view_model(view)
    T === nothing && return true
    has_perms(u, required_perms(perms_map, T, req.method))
end
has_permission(p::DjangoModelPermissions, req, view) = model_permissions_ok(p.perms_map, req, view; authenticated_only = true)
has_permission(p::DjangoModelPermissionsOrAnonReadOnly, req, view) = model_permissions_ok(p.perms_map, req, view; authenticated_only = false)
has_permission(p::DjangoObjectPermissions, req, view) = model_permissions_ok(p.perms_map, req, view; authenticated_only = true)
function has_object_permission(p::DjangoObjectPermissions, req, view, obj)
    u = api_user(req)
    T = view_model(view)
    T === nothing && return true
    has_perms(u, required_perms(p.perms_map, T, req.method); obj = obj) && return true
    # (no: a 403 for a user who may read it, else a 404, so its existence isn't shown)
    req.method in DRF_SAFE_METHODS && throw(Http404())
    has_perms(u, required_perms(p.perms_map, T, "GET"); obj = obj) || throw(Http404())
    false
end

# --- exceptions ----------------------------------------------------------------------------------------------

"""
    APIException(status, detail = "A server error occurred."; code = "error", headers = [])
    ParseError(detail = "Malformed request.")                          # 400
    AuthenticationFailed(detail = "Incorrect authentication credentials.")   # 401 (403 without a WWW-Authenticate)
    NotAuthenticated(detail = "Authentication credentials were not provided.")  # 401 (likewise)
    NotFound(detail = "Not found.")                                    # 404
    MethodNotAllowed(method; detail = "Method \\"<method>\\" not allowed.")  # 405
    NotAcceptable(detail = "Could not satisfy the request Accept header.")    # 406
    UnsupportedMediaType(media_type; detail = "Unsupported media type \\"<media_type>\\" in request.")  # 415
    Throttled(wait = nothing; detail = nothing)                        # 429, "Request was throttled. Expected available in 3 seconds."

DRF's exceptions: throw one from an API's code (a queryset function, a `perform_*` hook, an action, a permission,
a filter, a typed route) to answer with its status and `{"detail": detail}`, or with `detail` as the whole body
when it's a Dict or a list. `code` is DRF's error code (`e.code`), `headers` go on the response (`Throttled`'s
`Retry-After` and the schemes' `WWW-Authenticate` are added for you). Each is a subtype of `APIException`, with the
fields `status`, `detail`, `code` and `headers`; `APIException(status, detail)` is one of no particular kind.
Juango's own `ValidationError` answers 400 with its errors, `Http404` 404 (`NotFound`) and `PermissionDenied`
403, with their messages, as DRF's exception handler does: see `exception_handler`.
"""
abstract type APIException <: Exception end
"`APIException(status, detail)`: an API exception of no particular kind (DRF's APIException with a status_code)."
mutable struct GenericAPIException <: APIException
    status::Int
    detail::Any
    code::String
    headers::Vector{Pair{String,String}}
end
api_headers(h) = Pair{String,String}[string(k) => string(v) for (k, v) in (h isa AbstractDict ? pairs(h) : h)]
APIException(status::Integer, detail = "A server error occurred."; code = "error", headers = Pair{String,String}[]) =
    GenericAPIException(Int(status), detail, string(code), api_headers(headers))
Base.showerror(io::IO, e::APIException) = print(io, nameof(typeof(e)), "(", e.status, "): ", e.detail)

for (T, status, msg, code) in ((:ParseError, 400, "Malformed request.", "parse_error"),
                               (:AuthenticationFailed, 401, "Incorrect authentication credentials.", "authentication_failed"),
                               (:NotAuthenticated, 401, "Authentication credentials were not provided.", "not_authenticated"),
                               (:NotFound, 404, "Not found.", "not_found"),
                               (:NotAcceptable, 406, "Could not satisfy the request Accept header.", "not_acceptable"))
    @eval begin
        mutable struct $T <: APIException
            status::Int
            detail::Any
            code::String
            headers::Vector{Pair{String,String}}
        end
        $T(detail = $msg; code = $code, headers = Pair{String,String}[]) = $T($status, detail, string(code), api_headers(headers))
    end
end
mutable struct MethodNotAllowed <: APIException
    status::Int
    detail::Any
    code::String
    headers::Vector{Pair{String,String}}
end
MethodNotAllowed(method::AbstractString; detail = "Method \"$method\" not allowed.", code = "method_not_allowed", headers = Pair{String,String}[]) =
    MethodNotAllowed(405, detail, string(code), api_headers(headers))
mutable struct UnsupportedMediaType <: APIException
    status::Int
    detail::Any
    code::String
    headers::Vector{Pair{String,String}}
end
UnsupportedMediaType(media_type::AbstractString; detail = "Unsupported media type \"$media_type\" in request.", code = "unsupported_media_type",
                     headers = Pair{String,String}[]) = UnsupportedMediaType(415, detail, string(code), api_headers(headers))
mutable struct Throttled <: APIException
    status::Int
    detail::Any
    code::String
    headers::Vector{Pair{String,String}}
    wait::Union{Nothing,Int}
end
function Throttled(wait = nothing; detail = nothing, code = "throttled", headers = Pair{String,String}[])
    w = wait === nothing ? nothing : ceil(Int, wait)
    d = something(detail, "Request was throttled.")
    w === nothing || (d *= " Expected available in $w second$(w == 1 ? "" : "s").")
    Throttled(429, d, string(code), api_headers(headers), w)
end

const DRF_PERMISSION_DENIED = "You do not have permission to perform this action."

# (the codes of the exception is_valid(...; raise_exception = true) throws, or an API exception's, as DRF's exc.get_codes())
serializer_errors_of(e::ValidationError) = coded_errors(Dict{String,Any}((k === :__all__ ? non_field_key() : string(k)) =>
    Any[ErrorDetail(Juango.error_text(d), something(d.code, "invalid")) for d in v] for (k, v) in e.details))
api_errors_of(e::APIException) = e.detail isa Union{AbstractDict,AbstractVector} ? coded_errors(e.detail, e.code) : ErrorDetail(string(e.detail), e.code)
get_codes(e::ValidationError) = get_codes(serializer_errors_of(e))
get_codes(e::APIException) = get_codes(api_errors_of(e))
get_full_details(e::ValidationError) = get_full_details(serializer_errors_of(e))
get_full_details(e::APIException) = get_full_details(api_errors_of(e))

"""
    exception_handler(exc, context) -> response or nothing

DRF's default exception handler (the `EXCEPTION_HANDLER` setting, or `API(...; exception_handler)`): an
`APIException`'s response (`{"detail": ...}`, or its Dict or list, with its headers and `Retry-After`), `Http404` as
`NotFound`, `PermissionDenied` as 403 and a `ValidationError` as 400 with its errors; `nothing` for anything else,
which then goes on as a server error. `context` has the `:request`, the `:view` (a viewset's `view.viewset` and
`view.action`, or a typed route's `view.route`) and the URL's `:kwargs`. A handler of your own takes the same
arguments and usually starts from this one's answer:

    function my_handler(exc, context)
        r = exception_handler(exc, context)
        r === nothing || (d = JSON.parse(String(r.body)); ...)
        r
    end
"""
function exception_handler(exc, context)
    if exc isa Http404
        exc = NotFound(exc.msg == Http404().msg ? "Not found." : exc.msg)
    elseif exc isa PermissionDenied
        exc = APIException(403, exc.msg == PermissionDenied().msg ? DRF_PERMISSION_DENIED : exc.msg; code = "permission_denied")
    elseif exc isa ValidationError
        nfk = string(api_setting(:NON_FIELD_ERRORS_KEY))
        return drf_json(Dict{String,Any}((k === :__all__ ? nfk : string(k)) => v for (k, v) in exc.errors), 400)
    end
    exc isa APIException || return nothing
    r = exc.detail isa Union{AbstractDict,AbstractVector} ? drf_json(exc.detail, exc.status) : drf_detail(exc.detail, exc.status)
    for (k, v) in exc.headers
        setheader!(r, k, v)
    end
    exc isa Throttled && exc.wait !== nothing && setheader!(r, "Retry-After", string(exc.wait))
    r
end

"""
(DRF's APIView.handle_exception) Bad credentials or none: 401 with the first scheme's `WWW-Authenticate`, or 403 when
it has none; then the API's exception handler, else the `EXCEPTION_HANDLER` setting's.
"""
function handle_api_exception(e, req, handler = nothing)
    if e isa Union{NotAuthenticated,AuthenticationFailed}
        schemes = get(req.meta, :drf_schemes, nothing)
        if schemes !== nothing
            h = isempty(schemes) ? nothing : authenticate_header(schemes[1], req)
            e.status = isempty(schemes) ? 403 : unauthenticated_status(schemes[1], req)
            e.status == 401 && h !== nothing && !any(p -> lowercase(p.first) == "www-authenticate", e.headers) &&
                push!(e.headers, "WWW-Authenticate" => h)
        end
    end
    h = something(handler, api_setting(:EXCEPTION_HANDLER))
    h(e, Dict{Symbol,Any}(:request => req, :view => get(req.meta, :drf_view, nothing), :kwargs => get(req.meta, :drf_kwargs, Dict{Symbol,Any}())))
end
"Run `f()`, answering the exceptions it throws as the exception handler says (others go on, to a 500)."
function guarded(f, req, handler = nothing)
    try
        f()
    catch e
        r = handle_api_exception(e, req, handler)
        r === nothing && rethrow()
        r
    end
end

"""
    path("500", server_error)     # or as your handler500 / handler400: JSON instead of HTML
    bad_request(req, exception = nothing)

DRF's generic error views: `{"error": "Server Error (500)"}` with 500, `{"error": "Bad Request (400)"}` with 400.
"""
server_error(req, args...; kw...) = drf_json(Dict("error" => "Server Error (500)"), 500)
bad_request(req, exception = nothing, args...; kw...) = drf_json(Dict("error" => "Bad Request (400)"), 400)

# --- authentication (DRF's authentication classes, #476) -----------------------------------------------------

"""
How a request says who it is (DRF's authentication classes): `authenticate_request(scheme, req)` returns
`nothing` when the request has no credentials for it, `(user, auth)` when they're good (`auth` is what
`request_auth(req)` gives: a token, or `nothing`), and throws `AuthenticationFailed("...")` when they're bad.
`authenticate_header(scheme, req)` is the `WWW-Authenticate` value of a 401, or `nothing` for a 403.
Built in: `SessionAuthentication()`, `BasicAuthentication()` and `TokenAuthentication()`.

A viewset tries its schemes in order (`authentication = [...]` on the viewset, else the API's `auth`, else
the session, then Basic, as DRF's defaults): the first to return a user wins, and a request none of them
recognises is anonymous, for the permissions to decide. A permission that says no to an anonymous request
answers 401 "Authentication credentials were not provided." with the first scheme's `WWW-Authenticate`, or
403 when it has none.
"""
abstract type BaseAuthentication end
authenticate_request(::BaseAuthentication, req) = nothing
authenticate_header(::BaseAuthentication, req) = nothing

"""
DRF's SessionAuthentication: the session's logged-in user. An unsafe request it authenticates must pass the
CSRF check (the API's routes are otherwise CSRF-exempt). No `WWW-Authenticate`: not logged in is a 403.
"""
struct SessionAuthentication <: BaseAuthentication end
"DRF's BasicAuthentication: `Authorization: Basic base64(username:password)`, checked by `authenticate`."
Base.@kwdef struct BasicAuthentication <: BaseAuthentication
    realm::String = "api"
end
"""
    RemoteUserAuthentication(; header = settings.REMOTE_USER_HEADER)

DRF's RemoteUserAuthentication: the user a front-end server authenticated, named by its `Remote-User` header
(`header`, else the `REMOTE_USER_HEADER` setting) and checked by `authenticate(req; remote_user = name)`, so with
`RemoteUserBackend()` in `AUTHENTICATION_BACKENDS`. An inactive or unknown user is anonymous. No `WWW-Authenticate`:
not authenticated is a 403. The proxy must remove the header from clients' requests, or anyone can send it.
"""
Base.@kwdef struct RemoteUserAuthentication <: BaseAuthentication
    header::Union{Nothing,String} = nothing
end
"DRF's TokenAuthentication: `Authorization: Token <key>` (`keyword` for another word), the key an `AuthToken`'s."
Base.@kwdef struct TokenAuthentication <: BaseAuthentication
    keyword::String = "Token"
end
"""
A typed API's `auth` function as a scheme (`api_key_auth`, `bearer_auth`, or one of your own): what it returns is
the user, `nothing` or `false` no credentials. Not authenticated is a 401 (django-ninja's answer).
"""
struct FunctionAuthentication <: BaseAuthentication
    check::Any
    header::Union{Nothing,String}
end
(f::FunctionAuthentication)(req) = f.check(req)

"The request's `auth` (DRF's request.auth): the token a `TokenAuthentication` found, else `nothing`."
request_auth(req) = get(req.meta, :request_auth, nothing)

const DRF_SAFE_METHODS = ("GET", "HEAD", "OPTIONS")

auth_header_parts(req) = split(something(header(req, "authorization", nothing), ""))

function authenticate_request(::SessionAuthentication, req)
    u = req.user
    u isa Juango.AbstractBaseUser && is_authenticated(u) || return nothing
    enforce_session_csrf(req)
    (u, nothing)
end
"(DRF's SessionAuthentication.enforce_csrf: when the API's dispatch hasn't checked it already)"
function enforce_session_csrf(req)
    req.method in DRF_SAFE_METHODS && return
    (get(req.meta, :drf_csrf_ok, false) || haskey(req.meta, :force_auth) || get(req.meta, :dont_enforce_csrf, false)) && return
    try
        check_csrf(req)
    catch e
        e isa CsrfFailure || rethrow()
        throw(APIException(403, "CSRF Failed: $(e.reason)"))
    end
    nothing
end

function authenticate_request(b::BasicAuthentication, req)
    parts = auth_header_parts(req)
    (isempty(parts) || lowercase(parts[1]) != "basic") && return nothing
    length(parts) == 1 && throw(AuthenticationFailed("Invalid basic header. No credentials provided."))
    length(parts) > 2 && throw(AuthenticationFailed("Invalid basic header. Credentials string should not contain spaces."))
    bad = AuthenticationFailed("Invalid basic header. Credentials not correctly base64 encoded.")
    raw = try base64decode(parts[2]) catch; throw(bad) end
    decoded = isvalid(String, raw) ? String(raw) : String(map(Char, raw))        # (UTF-8, else Latin-1, as DRF's)
    i = findfirst(':', decoded)
    i === nothing && throw(bad)
    u = authenticate(req; username = decoded[1:prevind(decoded, i)], password = decoded[nextind(decoded, i):end])
    u === nothing && throw(AuthenticationFailed("Invalid username/password."))
    Juango.user_is_active(u) || throw(AuthenticationFailed("User inactive or deleted."))
    (u, nothing)
end
authenticate_header(b::BasicAuthentication, req) = "Basic realm=\"$(b.realm)\""

remote_user_header(r::RemoteUserAuthentication) = something(r.header, Juango.settings.REMOTE_USER_HEADER)
function authenticate_request(r::RemoteUserAuthentication, req)
    name = header(req, remote_user_header(r), nothing)
    name === nothing && return nothing
    u = authenticate(req; remote_user = name)
    u !== nothing && Juango.user_is_active(u) ? (u, nothing) : nothing
end

function authenticate_request(t::TokenAuthentication, req)
    parts = auth_header_parts(req)
    (isempty(parts) || lowercase(parts[1]) != lowercase(t.keyword)) && return nothing
    length(parts) == 1 && throw(AuthenticationFailed("Invalid token header. No credentials provided."))
    length(parts) > 2 && throw(AuthenticationFailed("Invalid token header. Token string should not contain spaces."))
    key = parts[2]
    all(isascii, key) || throw(AuthenticationFailed("Invalid token header. Token string should not contain invalid characters."))
    tk = first(filter(AuthToken; key = String(key)))
    tk === nothing && throw(AuthenticationFailed("Invalid token."))
    u = tk.user
    u !== nothing && Juango.user_is_active(u) || throw(AuthenticationFailed("User inactive or deleted."))
    (u, tk)
end
authenticate_header(t::TokenAuthentication, req) = t.keyword

function authenticate_request(f::FunctionAuthentication, req)
    who = f.check(req)
    who === nothing || who === false ? nothing : (who, nothing)
end
authenticate_header(f::FunctionAuthentication, req) = f.header

"The status for a request no scheme authenticated (or whose credentials failed): 401 with a header, else 403."
unauthenticated_status(s::BaseAuthentication, req) = authenticate_header(s, req) === nothing ? 403 : 401
unauthenticated_status(::FunctionAuthentication, req) = 401
"Whether the request carries credentials for a scheme (so a later session isn't the one that authenticates it)."
claims_request(::BaseAuthentication, req) = false
claims_request(b::BasicAuthentication, req) = (p = auth_header_parts(req); !isempty(p) && lowercase(p[1]) == "basic")
claims_request(t::TokenAuthentication, req) = (p = auth_header_parts(req); !isempty(p) && lowercase(p[1]) == lowercase(t.keyword))
claims_request(::FunctionAuthentication, req) = header(req, "authorization", nothing) !== nothing
claims_request(r::RemoteUserAuthentication, req) = header(req, remote_user_header(r), nothing) !== nothing

"An `auth` value as a scheme: one already, `token_auth`, `session_auth`, or a function (a `FunctionAuthentication`)."
as_scheme(s::BaseAuthentication) = s
as_scheme(::typeof(session_auth)) = SessionAuthentication()
as_scheme(f) = FunctionAuthentication(f, nothing)
"An API's or a viewset's `auth`: nothing or `false` (none), a scheme or function, or a list of them, in order."
auth_schemes(x) = x === nothing || x === false ? BaseAuthentication[] :
                  x isa Union{AbstractVector,Tuple} ? BaseAuthentication[as_scheme(s) for s in x] : BaseAuthentication[as_scheme(x)]
"The `DEFAULT_AUTHENTICATION_CLASSES` setting (DRF's default: the session, then Basic)."
default_schemes() = auth_schemes(api_setting(:DEFAULT_AUTHENTICATION_CLASSES))

"The user of an authenticated request, as the API's code sees it (`req.user`, `req.meta[:api_auth]`, `request_auth`)."
function set_api_user!(req, @nospecialize(who), @nospecialize(auth))
    req.meta[:api_auth] = who
    req.meta[:request_auth] = auth
    req.meta[:api_authenticated] = true
    who isa Juango.AbstractBaseUser && (req.user = who)
    nothing
end

"The user and token of the test client's `force_authenticate!` (DRF's ForcedAuthentication), or `nothing`."
function forced_credentials(req)
    f = get(req.meta, :force_auth, nothing)
    f === nothing && return nothing
    f isa NamedTuple{(:user, :token)} ? (f.user, f.token) : (f, nothing)
end
"""
Authenticate a request with these schemes, in order (DRF's Request._authenticate): `true` when one of them (or
the test client's `force_authenticate!`) gives a user, `false` for an anonymous request. Bad credentials throw
`AuthenticationFailed`. A session's user the schemes don't include is not the request's user.
"""
function drf_authenticate!(req, schemes)
    forced = forced_credentials(req)
    if forced !== nothing
        set_api_user!(req, forced[1], forced[2])
        forced[1] === nothing && (req.user = nothing)        # (a token alone: no user, as DRF's)
        return true
    end
    for s in schemes
        r = authenticate_request(s, req)
        r === nothing && continue
        set_api_user!(req, r[1], r[2])
        return true
    end
    req.meta[:api_authenticated] = false
    # (DRF's UNAUTHENTICATED_USER and UNAUTHENTICATED_TOKEN)
    uu = api_setting(:UNAUTHENTICATED_USER)
    req.user = uu === nothing ? nothing : uu()
    req.meta[:request_auth] = api_setting(:UNAUTHENTICATED_TOKEN)
    false
end

"Authenticate for a viewset (bad credentials throw `AuthenticationFailed`, answered with the schemes' status and header)."
function viewset_authenticate(req, schemes)
    req.meta[:drf_schemes] = schemes
    drf_authenticate!(req, schemes)
    nothing
end

# --- throttling ----------------------------------------------------------------------------------------------

"""
    AnonRateThrottle(rate = nothing)                     # "100/day": anonymous requests, by client IP
    UserRateThrottle(rate = nothing)                     # "1000/hour": by user, anonymous ones by IP
    ScopedRateThrottle(scope = nothing, rate = nothing)  # one budget per scope, by user or IP

How often a viewset's routes may be called (DRF's throttles, `throttles = [...]` on a viewset, an
action or an API, else the `DEFAULT_THROTTLE_CLASSES` setting). A rate is `"number/period"`, the period `s`, `m`,
`h` or `d` (`second`, `minute`, `hour`, `day`); without one it's the `DEFAULT_THROTTLE_RATES` setting's for `"anon"`,
`"user"` or the scope (none for anon or user: not throttled; none for a scope is an error). A `ScopedRateThrottle`
without a scope takes the viewset's `throttle_scope` (none: not throttled). Past the rate a request gets 429
(`Throttled`) with a `Retry-After` header. The history is kept in the cache (`CACHES["default"]`). A throttle of
your own subtypes `BaseThrottle` and defines `throttle_wait(t, req, view)`: `nothing` to let the request through,
else the seconds to wait.
"""
abstract type BaseThrottle end
throttle_wait(::BaseThrottle, req, view) = nothing

struct AnonRateThrottle <: BaseThrottle
    rate::Union{Nothing,String}
end
AnonRateThrottle() = AnonRateThrottle(nothing)
struct UserRateThrottle <: BaseThrottle
    rate::Union{Nothing,String}
end
UserRateThrottle() = UserRateThrottle(nothing)
struct ScopedRateThrottle <: BaseThrottle
    scope::Union{Nothing,String}
    rate::Union{Nothing,String}
end
ScopedRateThrottle(scope = nothing) = ScopedRateThrottle(scope, nothing)

"A rate from the DEFAULT_THROTTLE_RATES setting (`nothing`: none)."
function default_rate(scope::AbstractString; required = false)
    rates = api_setting(:DEFAULT_THROTTLE_RATES)
    r = rates === nothing ? nothing : get(rates, scope, get(rates, Symbol(scope), missing))
    r === missing && required && throw(Juango.ImproperlyConfigured("No default throttle rate set for '$scope' scope"))
    r === missing ? nothing : r
end
throttle_rate(t::AnonRateThrottle, view) = t.rate === nothing ? default_rate("anon") : t.rate
throttle_rate(t::UserRateThrottle, view) = t.rate === nothing ? default_rate("user") : t.rate
function throttle_rate(t::ScopedRateThrottle, view)
    t.rate === nothing || return t.rate
    sc = throttle_scope_of(t, view)
    sc === nothing ? nothing : default_rate(sc; required = true)
end
"A scoped throttle's scope: its own, else the view's (a viewset's `throttle_scope`)."
throttle_scope_of(t::ScopedRateThrottle, view) =
    t.scope !== nothing ? t.scope : view isa ViewContext ? view.viewset.throttle_scope : nothing

"`\"100/day\"` => (100, 86400.0)."
function parse_rate(rate::AbstractString)
    num, period = split(rate, '/'; limit = 2)
    secs = Dict('s' => 1.0, 'm' => 60.0, 'h' => 3600.0, 'd' => 86400.0)[lowercase(strip(period))[1]]
    (parse(Int, strip(num)), secs)
end
"""
The client's identity for throttling (DRF's get_ident): `client_ip`, the socket's address or, with NUM_PROXIES, the one
the outermost proxy saw. (Unlike DRF's without NUM_PROXIES, never the whole X-Forwarded-For header: a client could
send a new one with each request and never be throttled.)
"""
throttle_ident(req) = something(client_ip(req), "")
user_ident(req) = (u = api_user(req); api_authenticated(req) && u isa Juango.AbstractBaseUser ? string(u.id) : nothing)

throttle_key(::AnonRateThrottle, req) = user_ident(req) === nothing ? "throttle_anon_" * throttle_ident(req) : nothing
throttle_key(::UserRateThrottle, req) = (u = user_ident(req); "throttle_user_" * something(u, throttle_ident(req)))
throttle_key(t::ScopedRateThrottle, req, scope) = (u = user_ident(req); "throttle_" * scope * "_" * something(u, throttle_ident(req)))
throttle_key(t, req, scope) = throttle_key(t, req)

# (DRF's SimpleRateThrottle: the request times in the period, newest first)
function throttle_wait(t::Union{AnonRateThrottle,UserRateThrottle,ScopedRateThrottle}, req, view)
    scope = t isa ScopedRateThrottle ? throttle_scope_of(t, view) : nothing
    t isa ScopedRateThrottle && scope === nothing && return nothing
    rate = throttle_rate(t, view)
    rate === nothing && return nothing
    key = throttle_key(t, req, scope)
    key === nothing && return nothing
    num, secs = parse_rate(rate)
    now = time()
    hist = filter(x -> x > now - secs, Float64[x for x in cache_get(key, Float64[])])
    if length(hist) >= num
        available = num - length(hist) + 1
        return available <= 0 ? nothing : (secs - (now - last(hist))) / available
    end
    pushfirst!(hist, now)
    cache_set(key, hist; timeout = ceil(Int, secs))
    nothing
end
"DRF's check_throttles: past any of them, `Throttled` with the longest wait."
function check_throttles(throttles, req, ctx)
    waits = Float64[]
    for t in throttles
        w = throttle_wait(t, req, ctx)
        w === nothing || push!(waits, Float64(w))
    end
    isempty(waits) || throw(Throttled(maximum(waits)))
    nothing
end

# --- pagination (DRF's rest_framework.pagination, #541) ------------------------------------------------------

"""
    BasePagination

How a list is paged (DRF's BasePagination): `PageNumberPagination`, `LimitOffsetPagination`, `CursorPagination`, or one
of your own, a subtype of `BasePagination` that defines

    JuangoREST.paginate_queryset(p::MyPagination, queryset, req, view = nothing)  # the page's rows; nothing: not paged
    JuangoREST.get_paginated_response(p::MyPagination, data)                      # the answer for the page's data

and, if it likes, `get_paginated_response_schema(p, schema)` (its OpenAPI shape), `get_html_context(p)` and `to_html(p)`
(the browsable API's controls, shown when it has a `display_page_controls` field that is `true`). A pagination keeps
the page it took, as DRF's does, so a view pages each request with a copy of its own (or a new one, given a type).
A built-in one inside yours does the paging (DRF's subclassing):

    struct LinkHeaderPagination <: BasePagination
        pages::PageNumberPagination
    end
    LinkHeaderPagination() = LinkHeaderPagination(PageNumberPagination(page_size = 20))
    JuangoREST.paginate_queryset(p::LinkHeaderPagination, qs, req, view = nothing) = paginate_queryset(p.pages, qs, req, view)
    function JuangoREST.get_paginated_response(p::LinkHeaderPagination, data)
        links = String[]
        (u = get_next_link(p.pages)) === nothing || push!(links, "<\$u>; rel=\\"next\\"")
        (u = get_previous_link(p.pages)) === nothing || push!(links, "<\$u>; rel=\\"prev\\"")
        r = JsonResponse(data); isempty(links) || setheader!(r, "Link", join(links, ", ")); r
    end
"""
abstract type BasePagination end
paginate_queryset(p::BasePagination, qs, req, view = nothing) =
    throw(ArgumentError("paginate_queryset(::$(typeof(p)), queryset, request, view) must be defined"))
get_paginated_response(p::BasePagination, data) =
    throw(ArgumentError("get_paginated_response(::$(typeof(p)), data) must be defined"))
"`get_paginated_response_schema(pagination, schema)`: the OpenAPI schema of a paged answer whose results are `schema`."
get_paginated_response_schema(p::BasePagination, schema) = schema
"`get_html_context(pagination)`: what the browsable API's page controls show (DRF's: `previous_url`, `next_url`, `page_links`)."
get_html_context(p::BasePagination) = Dict{String,Any}()
"`to_html(pagination)`: the browsable API's page controls, as HTML (the pagination's `template`, else the built-in ones)."
to_html(p::BasePagination) = ""
page_controls_shown(p) = hasfield(typeof(p), :display_page_controls) && getfield(p, :display_page_controls) === true

"""
    PageLink(url, number, is_active, is_break)

One link of the browsable API's page controls (DRF's PageLink); `PAGE_BREAK` stands for the pages left out.
"""
struct PageLink
    url::Union{Nothing,String}
    number::Union{Nothing,Int}
    is_active::Bool
    is_break::Bool
end
Base.:(==)(a::PageLink, b::PageLink) = a.url == b.url && a.number == b.number && a.is_active == b.is_active && a.is_break == b.is_break
const PAGE_BREAK = PageLink(nothing, nothing, false, true)

"""
The page numbers the controls show around page `current` of `final`, `nothing` for a break (DRF's
_get_displayed_page_numbers): all of them up to 5 pages, else the ends, the current page and its neighbours.
"""
function displayed_page_numbers(current::Integer, final::Integer)
    1 <= current <= final || throw(ArgumentError("page $current of $final"))
    final <= 5 && return Union{Nothing,Int}[i for i in 1:final]
    inc = Set{Int}([1, current - 1, current, current + 1, final])
    current <= 4 && push!(inc, 2, 3)
    current >= final - 3 && push!(inc, final - 1, final - 2)
    out = Union{Nothing,Int}[i for i in sort!(collect(inc)) if 0 < i <= final]
    current > 4 && insert!(out, 2, nothing)
    current < final - 3 && insert!(out, length(out), nothing)
    out
end
page_links(numbers, current, url_of) = PageLink[n === nothing ? PAGE_BREAK : PageLink(url_of(n), n, n == current, false) for n in numbers]

"""
This request's absolute URL with some query parameters changed (DRF's replace_query_param; `nothing` removes one, as
remove_query_param): the others are kept, blank and repeated ones too, sorted by name.
"""
function page_link(req, changes::Pair...)
    q = Dict{String,Vector{String}}(string(k) => String[string(v) for v in getlist(req.GET, k)] for k in keys(req.GET))
    for (k, v) in changes
        v === nothing ? delete!(q, string(k)) : (q[string(k)] = [string(v)])
    end
    ps = Pair{String,String}[k => v for k in sort!(collect(keys(q))) for v in q[k]]
    build_absolute_uri(req, req.path * (isempty(ps) ? "" : "?" * urlencode(ps)))
end
"(DRF's _positive_int) a query parameter as a whole number ≥ 0 (> 0 when `strict`), at most `cutoff`; else `nothing`."
function positive_int(raw, strict::Bool = false, cutoff = nothing)
    v = raw isa Integer ? Int(raw) : tryparse(Int, strip(string(raw)))
    (v === nothing || v < 0 || (v == 0 && strict)) && return nothing
    cutoff === nothing || cutoff == 0 ? v : min(v, cutoff)
end
page_count(qs) = qs isa QuerySet ? count(qs) : length(qs)
page_slice(qs, a, b) = b < a ? Any[] : qs isa QuerySet ? collect(Any, fetch(qs[a:b])) : collect(Any, qs[a:b])
divceil(a, b) = a ÷ b + (a % b == 0 ? 0 : 1)
"A pagination's `template`: `:default` (the built-in controls), `nothing` (none), or a template's name."
function pagination_html(p, builtin)
    t = p.template
    t === nothing && return ""
    t isa AbstractString ? Juango.render_to_string(t, get_html_context(p); request = p.request) : builtin()
end
function numbers_html(ctx)
    io = IOBuffer()
    esc(s) = escape_html(string(s))
    li(cls, url, label) = print(io, "<li", isempty(cls) ? "" : " class=\"$cls\"", "><a href=\"", url === nothing ? "#" : esc(url), "\">", label, "</a></li>")
    print(io, "<nav class=\"pagination\"><ul class=\"pagination\">")
    prev = ctx["previous_url"]
    li(prev === nothing ? "previous disabled" : "previous", prev, "&laquo;")
    for l in get(ctx, "page_links", PageLink[])
        l.is_break ? li("disabled", nothing, "&hellip;") : li(l.is_active ? "active" : "", l.url, l.number)
    end
    nxt = ctx["next_url"]
    li(nxt === nothing ? "next disabled" : "next", nxt, "&raquo;")
    print(io, "</ul></nav>")
    take_string!(io)
end
function previous_next_html(ctx)
    io = IOBuffer()
    print(io, "<nav class=\"pagination\"><ul class=\"pager\">")
    for (k, cls, label) in (("previous_url", "previous", "&laquo; Previous"), ("next_url", "next", "Next &raquo;"))
        u = ctx[k]
        print(io, "<li class=\"", cls, u === nothing ? " disabled" : "", "\"><a href=\"", u === nothing ? "#" : escape_html(u), "\">", label, "</a></li>")
    end
    print(io, "</ul></nav>")
    take_string!(io)
end
paged_schema(required, next, previous, schema; count = true) =
    Dict{String,Any}("type" => "object", "required" => required, "properties" => merge(
        count ? Dict{String,Any}("count" => Dict{String,Any}("type" => "integer", "example" => 123)) : Dict{String,Any}(),
        Dict{String,Any}("next" => Dict{String,Any}("type" => "string", "nullable" => true, "format" => "uri", "example" => next),
                         "previous" => Dict{String,Any}("type" => "string", "nullable" => true, "format" => "uri", "example" => previous),
                         "results" => schema)))

"""
    PageNumberPagination(; page_size = nothing, page_query_param = "page", page_size_query_param = nothing,
                         max_page_size = nothing, last_page_strings = ("last",), django_paginator_class = Paginator,
                         invalid_page_message = "Invalid page.", template = :default)

A list in numbered pages, as DRF's: `{"count", "next", "previous", "results"}` with absolute links, `?page=2`
(`page_query_param`; `?page=last`, by `last_page_strings`), and `?page_size=` when `page_size_query_param` names it
(at most `max_page_size`). `page_size` defaults to the `PAGE_SIZE` setting; with neither the list isn't paged.
`django_paginator_class` is `(items, page_size) -> paginator` (Juango's `Paginator` by default, whose `page` it takes);
`invalid_page_message` may say `{page_number}` and `{message}`. `template` draws the browsable API's controls
(`:default`, `nothing` for none, or a template's name, given `get_html_context`). The page and the request it took are
kept in `page` and `request`, as DRF's.
"""
Base.@kwdef mutable struct PageNumberPagination <: BasePagination
    page_size::Union{Nothing,Int} = nothing
    page_query_param::String = "page"
    page_size_query_param::Union{Nothing,String} = nothing
    max_page_size::Union{Nothing,Int} = nothing
    last_page_strings::Any = ("last",)
    django_paginator_class::Any = Juango.Paginator
    invalid_page_message::String = "Invalid page."
    template::Any = :default
    request::Any = nothing
    page::Any = nothing
    display_page_controls::Bool = false
end

"""
    LimitOffsetPagination(; default_limit = nothing, limit_query_param = "limit", offset_query_param = "offset",
                          max_limit = nothing, template = :default)

A list by `?limit=&offset=`, as DRF's: `{"count", "next", "previous", "results"}`. `default_limit` defaults to the
`PAGE_SIZE` setting; with neither (and no `?limit=`) the list isn't paged. A `?limit=` above `max_limit` is cut to it;
one that isn't a positive number is ignored, as is an `?offset=` that isn't a number.
"""
Base.@kwdef mutable struct LimitOffsetPagination <: BasePagination
    default_limit::Union{Nothing,Int} = nothing
    limit_query_param::String = "limit"
    offset_query_param::String = "offset"
    max_limit::Union{Nothing,Int} = nothing
    template::Any = :default
    request::Any = nothing
    count::Int = 0
    limit::Union{Nothing,Int} = nothing
    offset::Int = 0
    display_page_controls::Bool = false
end

"""
    CursorPagination(; page_size = nothing, ordering = "-created", cursor_query_param = "cursor",
                     page_size_query_param = nothing, max_page_size = nothing, invalid_cursor_message = "Invalid cursor",
                     template = :default)

A list in pages by an opaque cursor (DRF's CursorPagination): `{"next", "previous", "results"}`, with no count, and
pages that stay put when rows are added. `ordering` is a field (`"-created"`) or several (`["-created", "name"]`),
unchanging and not null; the primary key breaks ties, so rows with equal values are neither skipped nor repeated.
A viewset's `ordering_fields`/`ordering` (DRF's OrderingFilter) give the ordering when they're set. `page_size`
defaults to the `PAGE_SIZE` setting (neither: the list isn't paged, as DRF's).
"""
Base.@kwdef mutable struct CursorPagination <: BasePagination
    page_size::Union{Nothing,Int} = nothing
    cursor_query_param::String = "cursor"
    ordering::Any = "-created"
    page_size_query_param::Union{Nothing,String} = nothing
    max_page_size::Union{Nothing,Int} = nothing
    invalid_cursor_message::String = "Invalid cursor"
    template::Any = :default
    request::Any = nothing
    page::Vector{Any} = Any[]
    next_url::Union{Nothing,String} = nothing
    previous_url::Union{Nothing,String} = nothing
    display_page_controls::Bool = false
end

"""
    get_page_size(pagination, req)

(DRF's get_page_size) `?page_size=` (the `page_size_query_param`) when it is a positive number, at most `max_page_size`;
else `page_size`, else the `PAGE_SIZE` setting; `nothing`: not paged.
"""
function get_page_size(p::Union{PageNumberPagination,CursorPagination}, req)
    if p.page_size_query_param !== nothing
        raw = get(req.GET, p.page_size_query_param, nothing)
        raw === nothing || (v = positive_int(raw, true, p.max_page_size)) === nothing || return v
    end
    p.page_size === nothing ? api_setting(:PAGE_SIZE) : p.page_size
end

function paginate_queryset(p::PageNumberPagination, qs, req, view = nothing)
    p.request = req
    p.page = nothing
    p.display_page_controls = false
    size = get_page_size(p, req)
    size === nothing && return nothing
    pgr = p.django_paginator_class(qs, size)
    raw = string(get(req.GET, p.page_query_param, ""))
    number = isempty(raw) ? 1 : raw in String[string(s) for s in p.last_page_strings] ? pgr.num_pages : raw
    p.page = try
        number == "last" && throw(Juango.PageNotAnInteger("That page number is not an integer"))
        page(pgr, number)
    catch e
        e isa Juango.InvalidPage || rethrow()
        throw(NotFound(replace(p.invalid_page_message, "{page_number}" => raw, "{message}" => e.msg)))
    end
    p.display_page_controls = pgr.num_pages > 1 && p.template !== nothing
    collect(Any, p.page.object_list)
end
get_paginated_response(p::PageNumberPagination, data) =
    drf_json(Dict{String,Any}("count" => p.page.paginator.count, "next" => get_next_link(p), "previous" => get_previous_link(p),
                              "results" => data))
"`get_next_link(pagination)`: the next page's URL, or `nothing` (after `paginate_queryset`)."
get_next_link(p::PageNumberPagination) = p.page.has_next ? page_link(p.request, p.page_query_param => p.page.next_page_number) : nothing
"`get_previous_link(pagination)`: the previous page's URL, or `nothing` (page 1's has no page number)."
function get_previous_link(p::PageNumberPagination)
    p.page.has_previous || return nothing
    n = p.page.previous_page_number
    page_link(p.request, p.page_query_param => (n == 1 ? nothing : n))
end
get_paginated_response_schema(p::PageNumberPagination, schema) =
    paged_schema(["count", "results"], "http://api.example.org/accounts/?$(p.page_query_param)=4",
                 "http://api.example.org/accounts/?$(p.page_query_param)=2", schema)
function get_html_context(p::PageNumberPagination)
    url_of(n) = page_link(p.request, p.page_query_param => (n == 1 ? nothing : n))
    cur, fin = p.page.number, p.page.paginator.num_pages
    Dict{String,Any}("previous_url" => get_previous_link(p), "next_url" => get_next_link(p),
                     "page_links" => page_links(displayed_page_numbers(cur, max(fin, cur)), cur, url_of))
end
to_html(p::PageNumberPagination) = pagination_html(p, () -> numbers_html(get_html_context(p)))

"`get_limit(pagination, req)`: `?limit=` when it is a positive number (at most `max_limit`), else `default_limit`, else PAGE_SIZE."
function get_limit(p::LimitOffsetPagination, req)
    raw = get(req.GET, p.limit_query_param, nothing)
    raw === nothing || (v = positive_int(raw, true, p.max_limit)) === nothing || return v
    p.default_limit === nothing ? api_setting(:PAGE_SIZE) : p.default_limit
end
"`get_offset(pagination, req)`: `?offset=` when it is a number ≥ 0, else 0."
get_offset(p::LimitOffsetPagination, req) = (raw = get(req.GET, p.offset_query_param, nothing);
                                             raw === nothing ? 0 : something(positive_int(raw), 0))
function paginate_queryset(p::LimitOffsetPagination, qs, req, view = nothing)
    p.request = req
    p.display_page_controls = false
    p.limit = get_limit(p, req)
    p.limit === nothing && return nothing
    p.count = page_count(qs)
    p.offset = get_offset(p, req)
    p.display_page_controls = p.count > p.limit && p.template !== nothing
    (p.count == 0 || p.offset > p.count) && return Any[]
    page_slice(qs, p.offset + 1, min(p.offset + p.limit, p.count))
end
get_paginated_response(p::LimitOffsetPagination, data) =
    drf_json(Dict{String,Any}("count" => p.count, "next" => get_next_link(p), "previous" => get_previous_link(p), "results" => data))
get_next_link(p::LimitOffsetPagination) = p.offset + p.limit >= p.count ? nothing :
    page_link(p.request, p.limit_query_param => p.limit, p.offset_query_param => p.offset + p.limit)
get_previous_link(p::LimitOffsetPagination) = p.offset <= 0 ? nothing :
    page_link(p.request, p.limit_query_param => p.limit, p.offset_query_param => (p.offset - p.limit <= 0 ? nothing : p.offset - p.limit))
get_paginated_response_schema(p::LimitOffsetPagination, schema) =
    paged_schema(["count", "results"], "http://api.example.org/accounts/?$(p.offset_query_param)=400&$(p.limit_query_param)=100",
                 "http://api.example.org/accounts/?$(p.offset_query_param)=200&$(p.limit_query_param)=100", schema)
function get_html_context(p::LimitOffsetPagination)
    if p.limit > 0
        cur = divceil(p.offset, p.limit) + 1
        fin = max(divceil(p.count - p.offset, p.limit) + divceil(p.offset, p.limit), 1)
    else
        cur = fin = 1
    end
    cur = min(cur, fin)
    url_of(n) = n == 1 ? page_link(p.request, p.offset_query_param => nothing) :
                         page_link(p.request, p.offset_query_param => p.offset + (n - cur) * p.limit)
    Dict{String,Any}("previous_url" => get_previous_link(p), "next_url" => get_next_link(p),
                     "page_links" => page_links(displayed_page_numbers(cur, fin), cur, url_of))
end
to_html(p::LimitOffsetPagination) = pagination_html(p, () -> numbers_html(get_html_context(p)))

"""
    get_ordering(pagination::CursorPagination, req, queryset, view = nothing) -> Vector{String}

The cursor's ordering (DRF's): the view's OrderingFilter's (a viewset's `?ordering=` among its `ordering_fields`, else
its `ordering`) when it has one, else the pagination's `ordering`.
"""
function get_ordering(p::CursorPagination, req, qs, view = nothing)
    vs = view isa ViewContext ? view.viewset : view isa ViewSet ? view : nothing
    if vs !== nothing && (vs.ordering_fields !== nothing || vs.ordering !== nothing) && (of = viewset_ordering_filter(vs)) !== nothing
        o = requested_ordering(vs, req, of)
        isempty(o) || return o
    end
    o = p.ordering isa Union{AbstractString,Symbol} ? String[string(p.ordering)] : String[string(x) for x in p.ordering]
    isempty(o) && throw(ArgumentError("CursorPagination needs an `ordering`"))
    any(x -> occursin("__", x), o) && throw(ArgumentError(
        "Cursor pagination does not support double underscore lookups for orderings. Orderings should be an unchanging, " *
        "unique or nearly-unique field on the model, such as \"-created\" or \"pk\"."))
    o
end
"The cursor's keys: (name, descending, field or nothing for the primary key), the primary key last to break ties."
function cursor_keys(@nospecialize(T), ords)
    ks = Tuple{String,Bool,Any}[]
    for o in ords
        desc = startswith(o, '-')
        n = String(lstrip(o, '-'))
        f = n == "pk" ? nothing : findfield(modelmeta(T), Symbol(n))
        f === nothing && !(n in ("pk", "id")) && throw(ArgumentError("CursorPagination: $(nameof(T)) has no field \"$n\" to order by"))
        push!(ks, (n, desc, f))
    end
    any(k -> k[3] === nothing || k[3].primary_key, ks) || push!(ks, ("pk", last(ks)[2], nothing))
    ks
end
function cursor_value(o, n::String)
    o isa AbstractDict || return getproperty(o, Symbol(n))
    for k in (n, Symbol(n), (n == "pk" ? ("id", :id) : ())...)
        haskey(o, k) && return o[k]
    end
    nothing
end
encode_cursor(d) = base64encode(JSON.json(d))
function decode_cursor(raw)
    d = try JSON.parse(String(base64decode(raw))) catch; nothing end
    d isa AbstractDict && haskey(d, "r") && get(d, "p", nothing) isa AbstractVector && !isempty(d["p"]) ? d : nothing
end
"A row's place in the ordering, as a cursor keeps it (as many keys as the row has: a `values()` row may lack the key)."
function cursor_position(ks, o)
    pos = Any[]
    for (n, _, f) in ks
        v = cursor_value(o, n)
        v === nothing && break
        push!(pos, f === nothing ? (v isa UUID ? string(v) : v) : value_to_json(f, v))
    end
    pos
end
"`cursor_link(pagination, reverse, position)`: the URL of the page after (or with `reverse`, before) `position`."
cursor_link(p::CursorPagination, rev::Bool, pos) =
    page_link(p.request, p.cursor_query_param => encode_cursor(Dict{String,Any}("r" => rev, "p" => pos)))
function paginate_queryset(p::CursorPagination, qs, req, view = nothing)
    p.request = req
    p.page = Any[]
    p.next_url = p.previous_url = nothing
    p.display_page_controls = false
    size = get_page_size(p, req)
    size === nothing && return nothing
    T = model_of(qs)
    ks = cursor_keys(T, get_ordering(p, req, qs, view))
    raw = get(req.GET, p.cursor_query_param, nothing)
    rev, pos, rawpos = false, nothing, nothing
    if raw isa AbstractString && !isempty(raw)
        c = decode_cursor(raw)
        (c === nothing || length(c["p"]) > length(ks)) && throw(NotFound(p.invalid_cursor_message))
        rev, rawpos = c["r"] === true, c["p"]
        pos = try
            Any[f === nothing ? pk_value(T, x) : value_from_json(f, x) for ((_, _, f), x) in zip(ks, rawpos)]
        catch
            throw(NotFound(p.invalid_cursor_message))
        end
    end
    q = qs
    if pos !== nothing
        # (rows after the cursor's: a greater first key, or an equal one and a greater second, ...)
        cond = nothing
        for i in eachindex(pos)
            n, desc, _ = ks[i]
            c = Q(Symbol(n * "__" * (desc ⊻ rev ? "lt" : "gt")) => pos[i])
            for j in 1:i-1
                c = c & Q(Symbol(ks[j][1]) => pos[j])
            end
            cond = cond === nothing ? c : cond | c
        end
        q = filter(q, cond)
    end
    q = order_by(q, String[(desc ⊻ rev ? "-" : "") * n for (n, desc, _) in ks]...)
    rows = collect(Any, fetch(q[1:size+1]))
    more = length(rows) > size
    more && pop!(rows)
    rev && reverse!(rows)
    has_next, has_prev = rev ? (true, more) : (more, pos !== nothing)
    if isempty(rows)
        # (an empty page from a cursor: the way back is from the cursor's own place)
        rawpos === nothing || (rev ? (p.next_url = cursor_link(p, false, rawpos)) : (p.previous_url = cursor_link(p, true, rawpos)))
    else
        has_next && (p.next_url = cursor_link(p, false, cursor_position(ks, last(rows))))
        has_prev && (p.previous_url = cursor_link(p, true, cursor_position(ks, first(rows))))
    end
    p.display_page_controls = (p.next_url !== nothing || p.previous_url !== nothing) && p.template !== nothing
    p.page = rows
end
get_paginated_response(p::CursorPagination, data) =
    drf_json(Dict{String,Any}("next" => p.next_url, "previous" => p.previous_url, "results" => data))
get_next_link(p::CursorPagination) = p.next_url
get_previous_link(p::CursorPagination) = p.previous_url
get_paginated_response_schema(p::CursorPagination, schema) =
    paged_schema(["results"], "http://api.example.org/accounts/?$(p.cursor_query_param)=cD00ODY%3D",
                 "http://api.example.org/accounts/?$(p.cursor_query_param)=cj0xJnA9NDg3", schema; count = false)
get_html_context(p::CursorPagination) = Dict{String,Any}("previous_url" => p.previous_url, "next_url" => p.next_url)
to_html(p::CursorPagination) = pagination_html(p, () -> previous_next_html(get_html_context(p)))

"A pagination for one request (DRF makes one per view): a type is made, an instance copied (it keeps its page)."
fresh_pagination(p) = p isa Type ? p() : deepcopy(p)

# --- filtering -----------------------------------------------------------------------------------------------

"""
    BaseFilterBackend

A filter backend (DRF's `filter_backends`): `SearchFilter()`, `filters.OrderingFilter()`, `DjangoFilterBackend()`, or one
of your own, a subtype that defines `JuangoREST.filter_queryset(backend, req, qs, view)` (DRF's
`filter_queryset(request, queryset, view)`; `view` the viewset) and, for the OpenAPI document,
`get_schema_operation_parameters(backend, view)`. A plain function `(qs, req, viewset) -> qs` is a backend too.
"""
abstract type BaseFilterBackend end
filter_queryset(b::BaseFilterBackend, req, qs, view) = throw(ArgumentError(".filter_queryset() must be overridden."))

"""
    SearchFilter(; search_param = <SEARCH_PARAM>)

DRF's SearchFilter: every term of `?search=` (the `SEARCH_PARAM` setting) matches one of the viewset's `search_fields`
(`^` starts with, `=` exact, `\$` regex, `@` full text; else `icontains`).
"""
Base.@kwdef struct SearchFilter <: BaseFilterBackend
    search_param::Union{Nothing,String} = nothing
end
"""
    filters.OrderingFilter(; ordering_param = <ORDERING_PARAM>)

DRF's OrderingFilter: `?ordering=-created,name` (the `ORDERING_PARAM` setting) among the viewset's `ordering_fields`
(others ignored), else its `ordering`. (Juango's own `OrderingFilter` is django-filter's, for a `FilterSet`.)
"""
Base.@kwdef struct RestOrderingFilter <: BaseFilterBackend
    ordering_param::Union{Nothing,String} = nothing
end
Base.show(io::IO, b::RestOrderingFilter) = print(io, "OrderingFilter(", b.ordering_param === nothing ? "" : "ordering_param = $(repr(b.ordering_param))", ")")
"""
    DjangoFilterBackend()

django-filter's DjangoFilterBackend: the viewset's `filterset_fields` (exact matches) or `filterset`; bad values answer 400.
"""
struct DjangoFilterBackend <: BaseFilterBackend end
const BUILTIN_FILTER_BACKENDS = (DjangoFilterBackend, SearchFilter, RestOrderingFilter)

"""
The viewset's filter backends (DRF's `filter_backends`): its own, else the `DEFAULT_FILTER_BACKENDS` setting's. When
none of them is a built-in one (`DjangoFilterBackend`, `SearchFilter`, `OrderingFilter`), the three built-ins come first
(those of them the viewset configures: `filterset_fields`/`filterset`, `search_fields`, `ordering_fields`/`ordering`), so
a viewset filters without naming them; once one is named, only those named run, in their order (DRF's).
"""
function viewset_filter_backends(vs)
    vs.filter_backends !== nothing && isempty(vs.filter_backends) && return Any[]     # (DRF's filter_backends = []: none at all)
    bs = Any[as_instance(b) for b in (vs.filter_backends === nothing ? api_setting(:DEFAULT_FILTER_BACKENDS) : vs.filter_backends)]
    any(b -> b isa Union{BUILTIN_FILTER_BACKENDS...}, bs) && return bs
    vcat(Any[DjangoFilterBackend(), SearchFilter(), RestOrderingFilter()], bs)
end
"The viewset's OrderingFilter backend, or `nothing` when it has none."
function viewset_ordering_filter(vs)
    bs = viewset_filter_backends(vs)
    i = findfirst(b -> b isa RestOrderingFilter, bs)
    i === nothing ? nothing : bs[i]
end
"Run one filter backend: a `BaseFilterBackend`'s `filter_queryset(b, req, qs, view)`, else a function `(qs, req, viewset)`."
run_filter_backend(b, vs, qs, req) = b isa BaseFilterBackend ? filter_queryset(b, req, qs, vs) : b(qs, req, vs)

filter_queryset(b::SearchFilter, req, qs, view) = search_queryset(view, qs, req, something(b.search_param, string(api_setting(:SEARCH_PARAM))))
filter_queryset(b::RestOrderingFilter, req, qs, view) = ordering_queryset(view, qs, req, b)
filter_queryset(::DjangoFilterBackend, req, qs, view) = filterset_queryset(view, qs, req)

"DRF's SearchFilter: every term of `?search=` (the `SEARCH_PARAM` setting) matches one of the fields (`^` starts with, `=` exact, `\$` regex, `@` full text)."
function search_queryset(vs, qs, req, param = string(api_setting(:SEARCH_PARAM)))
    isempty(vs.search_fields) && return qs
    raw = get(req.GET, param, "")
    terms = split(replace(string(raw), ',' => ' '))
    isempty(terms) && return qs
    for t in terms
        q = nothing
        for s in vs.search_fields
            lookup = startswith(s, '^') ? "istartswith" : startswith(s, '=') ? "iexact" : startswith(s, '\$') ? "iregex" :
                     startswith(s, '@') ? "search" : "icontains"
            name = lookup == "icontains" ? s : s[2:end]
            qq = Q(Symbol(name * "__" * lookup) => t)
            q = q === nothing ? qq : q | qq
        end
        qs = filter(qs, q)
    end
    any(s -> occursin("__", s), vs.search_fields) ? distinct(qs) : qs
end
"The fields `?ordering=` may name: `ordering_fields`, or with `:__all__` the serializer's readable model fields."
function orderable(vs)
    vs.ordering_fields === :__all__ || return String[string(x) for x in vs.ordering_fields]
    s = vs.serializer
    String[string(n) for n in s.fields if !(n in s.write_only) &&
           (n in (:id, :pk) || ((f = findfield(modelmeta(vs.model), n)) !== nothing && f.kind !== :m2m))]
end
"DRF's OrderingFilter: `?ordering=-created,name` (the `ORDERING_PARAM` setting) among the allowed fields (others ignored), else `ordering`."
function ordering_queryset(vs, qs, req, b = RestOrderingFilter())
    fields = requested_ordering(vs, req, b)
    isempty(fields) ? qs : order_by(qs, fields...)
end
"The OrderingFilter's ordering for a request (DRF's OrderingFilter.get_ordering): `?ordering=`'s allowed fields, else `ordering`."
function requested_ordering(vs, req, b = RestOrderingFilter())
    fields = String[]
    raw = get(req.GET, something(b.ordering_param, string(api_setting(:ORDERING_PARAM))), nothing)
    if raw isa AbstractString && vs.ordering_fields !== nothing
        allowed = orderable(vs)
        for t in split(raw, ',')
            t = strip(t)
            !isempty(t) && lstrip(t, '-') in allowed && push!(fields, t)
        end
    end
    isempty(fields) && vs.ordering !== nothing && (fields = String[string(x) for x in vs.ordering])
    fields
end
"django-filter's DjangoFilterBackend: `filterset_fields` (exact matches) or a `filterset`; bad values answer 400."
function filterset_queryset(vs, qs, req)
    vs.filterset === nothing && vs.filterset_fields === nothing && return qs
    fs = vs.filterset === nothing ? FilterSet(vs.model; fields = vs.filterset_fields, data = req.GET, queryset = qs, request = req) :
         vs.filterset(qs, req)
    errs = fs.form.errors
    isempty(errs) || throw(APIException(400, Dict{String,Any}(string(k) => v for (k, v) in errs)))
    fs.qs
end

# --- viewsets ------------------------------------------------------------------------------------------------

struct ExtraAction
    name::String
    detail::Bool
    methods::Vector{String}
    url_path::String
    url_name::String
    handler::Any
    permissions::Union{Nothing,Vector{Any}}
    throttles::Union{Nothing,Vector{Any}}
    decorators::Vector{Any}
end

"""
    ModelViewSet(Model; serializer, queryset = objects(Model), permissions = nothing,
                 lookup = :pk, lookup_url_kwarg = nothing, lookup_value_regex = nothing, basename = nothing,
                 actions = [:list, :create, :retrieve, :update, :partial_update, :destroy],
                 pagination = nothing, filter_queryset = nothing, get_serializer = nothing, get_object = nothing,
                 perform_create = nothing, perform_update = nothing, perform_destroy = nothing,
                 search_fields = [], ordering_fields = nothing, ordering = nothing, filterset_fields = nothing,
                 filterset = nothing, filter_backends = nothing, throttles = nothing, throttle_scope = nothing,
                 authentication = nothing, list = nothing, create = nothing, retrieve = nothing, update = nothing,
                 partial_update = nothing, destroy = nothing)
    ReadOnlyModelViewSet(Model; ...)      (list and retrieve)

A model's REST endpoints from one declaration (DRF's ModelViewSet), mounted with `add_viewset!(api,
prefix, viewset)`. `queryset` may be a function of the request (`req -> filter(Sample; owner = req.user)`);
`filter_queryset = (qs, req) -> qs` narrows lists and lookups; `get_serializer = (req, action) -> serializer`
picks one per action (DRF's get_serializer_class). `perform_create = (ser, req) -> save!(ser; owner = req.user)` (and
`perform_update`, `perform_destroy = (obj, req) -> ...`) replace the plain saves. Add more routes with `action!`.

An object is found by `lookup` (DRF's lookup_field) from the URL's `{lookup_url_kwarg}` (`lookup` by default), whose
values match `lookup_value_regex` (any text without a slash by default); `get_object = view -> obj` finds it your own way
(DRF's get_object). An action of your own replaces the built-in one (DRF's overridden methods): `list = req -> ...`,
`create = req -> ...`, `retrieve = (req, pk) -> ...` (and `update`, `partial_update`, `destroy`), returning a response
or anything `JsonResponse` takes; in them, `get_object(req)`, `get_queryset(req)`, `filter_queryset(req, qs)`,
`get_serializer(req, obj; data = request_data(req))`, `paginate_queryset(req, qs)` and `get_paginated_response(req, data)`
are DRF's GenericAPIView methods, and `current_view(req)` is DRF's `self` (`.action`, `.kwargs`, `.viewset`).

Filtering, as DRF's filter backends (lists, and the lookups of the object routes):
- `search_fields = [:name, "plate__name", "^code"]`: `?search=a b` (SearchFilter).
- `ordering_fields = [:name, :created]` (or `:__all__`): `?ordering=-created,name`; `ordering = ["-created"]`
  is the default (OrderingFilter).
- `filterset_fields = [:plate, :status]` (or a Dict of lookups, as `FilterSet`'s `fields`), or
  `filterset = (qs, req) -> FilterSet(...; data = req.GET, queryset = qs)`: `?status=done` (DjangoFilterBackend).
- `filter_backends = [(qs, req, viewset) -> qs]`: filters of your own, after those. `filter_backends = []` runs no
  filters at all, not those either (DRF's empty filter_backends).

`throttles = [AnonRateThrottle("100/day"), UserRateThrottle("1000/day")]` limits the request rate (`throttle_scope`
names the viewset's `ScopedRateThrottle` scope); `pagination` is a `PageNumberPagination`, `LimitOffsetPagination`,
`CursorPagination` or one of your own (see `BasePagination`), as an instance or a type (DRF's pagination_class).
`authentication = [TokenAuthentication(), SessionAuthentication()]` replaces the API's `auth` for this viewset (DRF's
authentication_classes; see `BaseAuthentication`). `basename` names its URLs (`"<basename>-list"`, `"<basename>-detail"`;
the model's name in lower case by default, as DRF's routers).

API-wide defaults: what `permissions`, `throttles`, `pagination` and `filter_backends` leave out (`nothing`) is the
API's (`API(...; permissions, throttles)`), else the `REST_FRAMEWORK` setting's (`DEFAULT_PERMISSION_CLASSES`, AllowAny
by default; `DEFAULT_THROTTLE_CLASSES`; `DEFAULT_PAGINATION_CLASS` with `PAGE_SIZE`; `DEFAULT_FILTER_BACKENDS`: see
`api_setting`). `pagination = false` turns a default pagination off. Permissions and throttles may be given as types
(`IsAuthenticated`), as DRF's classes.

See also `GenericViewSet` (the actions you pick), `ViewSet` (no model: your own handlers) and the generic views
(`ListCreateAPIView` and the others).
"""
mutable struct ViewSet
    model::Any                                        # nothing: a viewset of its own handlers (DRF's ViewSet)
    serializer::Any                                   # a ModelSerializer or Serializer, or nothing
    queryset::Any
    permissions::Union{Nothing,Vector{Any}}           # nothing: the API's, else DEFAULT_PERMISSION_CLASSES
    lookup::Symbol
    actions::Vector{Symbol}
    pagination::Any                                   # nothing: DEFAULT_PAGINATION_CLASS; false: none
    filter_queryset::Any
    get_serializer::Any
    perform_create::Any
    perform_update::Any
    perform_destroy::Any
    extra::Vector{ExtraAction}
    search_fields::Vector{String}
    ordering_fields::Any
    ordering::Union{Nothing,Vector{String}}
    filterset_fields::Any
    filterset::Any
    filter_backends::Union{Nothing,Vector{Any}}       # nothing: DEFAULT_FILTER_BACKENDS
    throttles::Union{Nothing,Vector{Any}}             # nothing: the API's, else DEFAULT_THROTTLE_CLASSES
    authentication::Any                 # nothing: the API's
    throttle_scope::Union{Nothing,String}
    handlers::Dict{Symbol,Any}                        # own actions (list, create, retrieve, ...) and a generic view's methods
    get_object::Any                                   # view -> obj (DRF's overridden get_object), or nothing
    basename::Union{Nothing,String}
    lookup_url_kwarg::Union{Nothing,Symbol}
    lookup_value_regex::Union{Nothing,String}
    label::String                                     # "ModelViewSet", "ListAPIView", ... (for messages)
    schema::Any                                       # its OpenAPI inspector (DRF's `schema`): nothing for AutoSchema(), false: left out
end
"A list of permissions or throttles (DRF's classes: a type is made with no arguments), or `nothing`."
policy_list(x) = x === nothing ? nothing : Any[as_instance(p) for p in (x isa Union{AbstractVector,Tuple} ? x : [x])]
as_instance(x) = x isa Type ? x() : x

const VIEWSET_ACTIONS = (:list, :create, :retrieve, :update, :partial_update, :destroy)
const DETAIL_ACTIONS = (:retrieve, :update, :partial_update, :destroy)

"A viewset of any kind (see `ModelViewSet`): `T` the model, or `nothing` (taken from a `queryset` when it's one)."
function make_viewset(@nospecialize(T), label::AbstractString; serializer = nothing, queryset = nothing, permissions = nothing,
                      lookup = :pk, actions = Symbol[], pagination = nothing, filter_queryset = nothing, get_serializer = nothing,
                      perform_create = nothing, perform_update = nothing, perform_destroy = nothing, search_fields = String[],
                      ordering_fields = nothing, ordering = nothing, filterset_fields = nothing, filterset = nothing,
                      filter_backends = nothing, throttles = nothing, throttle_scope = nothing, authentication = nothing,
                      get_object = nothing, basename = nothing, lookup_url_kwarg = nothing, lookup_value_regex = nothing,
                      list = nothing, create = nothing, retrieve = nothing, update = nothing, partial_update = nothing,
                      destroy = nothing, schema = nothing)
    handlers = Dict{Symbol,Any}()
    for (k, h) in ((:list, list), (:create, create), (:retrieve, retrieve), (:update, update), (:partial_update, partial_update),
                   (:destroy, destroy))
        h === nothing || (handlers[k] = h)
    end
    acts = Symbol[Symbol(a) for a in actions]
    for a in acts
        a in VIEWSET_ACTIONS || throw(ArgumentError("$label: unknown action :$a"))
    end
    for a in VIEWSET_ACTIONS
        haskey(handlers, a) && !(a in acts) && push!(acts, a)
    end
    T === nothing && queryset isa QuerySet && (T = model_of(queryset))
    if T === nothing && queryset === nothing
        for a in acts
            haskey(handlers, a) && continue
            need = a === :list ? "a model or a queryset" : a === :create ? (serializer === nothing ? "a serializer" : nothing) :
                   (get_object === nothing ? "a model, a queryset or get_object" : nothing)
            need === nothing || throw(ArgumentError("$label: the action :$a needs $need, or a handler of its own ($a = ...)"))
        end
    end
    ViewSet(T, serializer, queryset, policy_list(permissions), Symbol(lookup), acts, as_instance(pagination), filter_queryset,
            get_serializer, perform_create, perform_update, perform_destroy, ExtraAction[], String[string(x) for x in search_fields],
            ordering_fields === nothing || ordering_fields === :__all__ ? ordering_fields : Symbol[Symbol(x) for x in ordering_fields],
            ordering === nothing ? nothing : String[string(x) for x in (ordering isa AbstractVector ? ordering : [ordering])],
            filterset_fields, filterset, filter_backends === nothing ? nothing : collect(Any, filter_backends), policy_list(throttles),
            authentication === nothing ? nothing : auth_schemes(authentication), throttle_scope === nothing ? nothing : string(throttle_scope),
            handlers, get_object, basename === nothing ? nothing : string(basename), lookup_url_kwarg === nothing ? nothing : Symbol(lookup_url_kwarg),
            lookup_value_regex === nothing ? nothing : string(lookup_value_regex), String(label), schema)
end
function ModelViewSet(T::Type; serializer = nothing, actions = [:list, :create, :retrieve, :update, :partial_update, :destroy], kw...)
    # (as DRF's serializer_class: a ModelSerializer naming its fields, so nothing is exposed by default)
    serializer === nothing && throw(ArgumentError(
        "ModelViewSet($(nameof(T))) needs a serializer: serializer = ModelSerializer($(nameof(T)); fields = [...])"))
    make_viewset(T, "ModelViewSet"; serializer, actions, kw...)
end
ReadOnlyModelViewSet(T::Type; kw...) = ModelViewSet(T; kw..., actions = [:list, :retrieve])
"""
    GenericViewSet(Model; actions = [], serializer = nothing, ..., list = nothing, retrieve = nothing, ...)
    GenericViewSet(; queryset, ...)

DRF's GenericViewSet with the mixins you choose: `actions = [:list, :retrieve]` are the built-in ones (DRF's
ListModelMixin, RetrieveModelMixin, ...), and an action given as a handler (`list = req -> ...`, `retrieve = (req, pk)
-> ...`) is your own. Takes `ModelViewSet`'s options; the serializer is needed only by the built-in actions.
"""
GenericViewSet(T::Type; actions = Symbol[], kw...) = make_viewset(T, "GenericViewSet"; actions, kw...)
GenericViewSet(; actions = Symbol[], kw...) = make_viewset(nothing, "GenericViewSet"; actions, kw...)
"""
    ViewSet(; list = nothing, create = nothing, retrieve = nothing, update = nothing, partial_update = nothing,
            destroy = nothing, basename = nothing, lookup = :pk, lookup_value_regex = nothing, permissions = nothing,
            authentication = nothing, throttles = nothing, throttle_scope = nothing, serializer = nothing)

DRF's ViewSet: a viewset of your own handlers, without a model: `list = req -> ...` and `create = req -> ...` at
`prefix`, `retrieve = (req, pk) -> ...` (and `update`, `partial_update`, `destroy`) at `prefix/{pk}`, each returning a
response or anything `JsonResponse` takes. `action!` adds more (a detail action's handler gets the URL's `pk`). Mount it
with `add_viewset!(api, prefix, viewset; basename = "...")` (DRF's router needs a basename without a queryset). The
request's data is `request_data(req)`; authentication, permissions and throttles are a viewset's.
"""
ViewSet(; kw...) = make_viewset(nothing, "ViewSet"; kw...)
function Base.show(io::IO, v::ViewSet)
    print(io, v.label == "ModelViewSet" || v.label == "ViewSet" ? "ViewSet" : v.label, "(", v.model === nothing ? something(v.basename, "") : nameof(v.model), ")")
end

"""
    action!(handler, viewset, name; detail = false, methods = ["GET"], url_path = name, url_name = <name with dashes>,
            permissions = nothing, throttles = nothing, decorators = [])

An extra route of a viewset (DRF's @action): `handler(req)` at `prefix/url_path`, or with `detail = true`
`handler(req, obj)` at `prefix/{pk}/url_path` (the object found as retrieve finds it, its object
permissions checked; a `ViewSet` without a model gets the URL's `pk`). It returns a response, or anything `JsonResponse`
takes. Its URL is named `"<basename>-<url_name>"`, `url_name` being the name with `_` as `-` (DRF's).
"""
function action!(handler, vs::ViewSet, name::AbstractString; detail::Bool = false, methods = ["GET"], url_path = name, url_name = nothing,
                 permissions = nothing, throttles = nothing, decorators = Any[])
    push!(vs.extra, ExtraAction(string(name), detail, uppercase.(string.(collect(methods))), strip(string(url_path), '/'),
                                url_name === nothing ? replace(string(name), '_' => '-') : string(url_name), handler,
                                policy_list(permissions), policy_list(throttles), collect(Any, decorators)))
    handler
end

"""
What a viewset's (or generic view's) code sees as the view, DRF's `self`: `view.viewset`, `view.action` (the action's
name: `:list`, `:retrieve`, an extra action's, or a generic view's method, `:get`), `view.request`, `view.kwargs` (the
URL's), and the permissions and authentication schemes in force. `current_view(req)` gives it.
"""
struct ViewContext
    viewset::ViewSet
    action::Symbol
    request::Any
    kwargs::Dict{Symbol,Any}
    api::Any
    permissions::Vector{Any}
    schemes::Vector{Any}
end
ViewContext(vs::ViewSet, action::Symbol) = ViewContext(vs, action, nothing, Dict{Symbol,Any}(), nothing, Any[], Any[])

drf_json(x, status = 200) = JsonResponse(x; status = status)
drf_detail(msg, status) = drf_json(Dict("detail" => msg), status)

"""
A permission's no (DRF's permission_denied): `PermissionDenied` with its message (403), or for a request no scheme
authenticated, `NotAuthenticated`: 401 with the first scheme's WWW-Authenticate, or 403 when it has none (with no
schemes at all, the permission's message).
"""
function deny(req, p, schemes)
    (api_authenticated(req) || isempty(schemes)) && throw(PermissionDenied(permission_message(p)))
    throw(NotAuthenticated())
end
function check_permissions(vs, perms, req, ctx, schemes)
    for p in perms
        has_permission(p, req, ctx) || deny(req, p, schemes)
    end
    nothing
end
function check_object_permissions(vs, perms, req, ctx, obj, schemes)
    for p in perms
        has_object_permission(p, req, ctx, obj) || deny(req, p, schemes)
    end
    nothing
end
"The viewset's permissions, else its API's, else DEFAULT_PERMISSION_CLASSES."
viewset_permissions(vs, api = nothing) = vs.permissions !== nothing ? vs.permissions :
                                         api !== nothing && api.permissions !== nothing ? api.permissions : api_setting(:DEFAULT_PERMISSION_CLASSES)
"The viewset's throttles, else its API's, else DEFAULT_THROTTLE_CLASSES."
viewset_throttles(vs, api = nothing) = vs.throttles !== nothing ? vs.throttles :
                                       api !== nothing && api.throttles !== nothing ? api.throttles : api_setting(:DEFAULT_THROTTLE_CLASSES)
"The viewset's pagination (`false`: none), else DEFAULT_PAGINATION_CLASS."
viewset_pagination(vs) = vs.pagination === false ? nothing : vs.pagination === nothing ? api_setting(:DEFAULT_PAGINATION_CLASS) : vs.pagination

viewset_label(vs::ViewSet) = vs.model === nothing ? vs.label : vs.label * "(" * string(nameof(vs.model)) * ")"
"(DRF's get_queryset) The viewset's `queryset` (a function of the request called), else all of its model's rows."
function viewset_queryset(vs::ViewSet, req)
    vs.queryset isa Function && return vs.queryset(req)
    vs.queryset === nothing || return vs.queryset
    vs.model === nothing && throw(Juango.ImproperlyConfigured(
        "'$(viewset_label(vs))' should either include a `queryset` attribute, or override the `get_queryset()` method."))
    objects(vs.model)
end
"(DRF's filter_queryset) `filter_queryset`, then the filter backends."
function apply_filters(vs::ViewSet, qs, req)
    vs.filter_queryset === nothing || (qs = vs.filter_queryset(qs, req))
    for b in viewset_filter_backends(vs)
        qs = run_filter_backend(b, vs, qs, req)
    end
    qs
end
base_queryset(vs::ViewSet, req) = apply_filters(vs, viewset_queryset(vs, req), req)
serializer_for(vs::ViewSet, req, action) = vs.get_serializer === nothing ? vs.serializer : vs.get_serializer(req, action)
function find_object(vs::ViewSet, req, raw)
    qs = base_queryset(vs, req)
    T = model_of(qs)
    v = if vs.lookup in (:pk, :id)
        pk_kind(T) === :uuid ? tryparse(UUID, raw) : natural_pk(T) ? raw : tryparse(Int, raw)
    else
        raw
    end
    v === nothing && return nothing
    first(filter(qs, Q(vs.lookup => v)))
end

# --- DRF's GenericAPIView methods, for actions and handlers of your own ----------------------------------------

"""
    current_view(req) -> ViewContext or nothing

The view handling the request (DRF's `self` in a view's method): a viewset's or generic view's `ViewContext`, a typed
route's `RouteContext`, or `nothing`.
"""
current_view(req) = get(req.meta, :drf_view, nothing)
view_ctx(v::ViewContext) = v
function view_ctx(req::Request)
    v = current_view(req)
    v isa ViewContext || throw(ArgumentError("the request isn't being handled by a viewset or a generic view"))
    v
end

"""
    get_queryset(req) / get_queryset(view)

DRF's GenericAPIView.get_queryset: the view's `queryset` (a function of the request called), else all of its model's
rows, before filtering.
"""
Juango.get_queryset(view::ViewContext) = viewset_queryset(view.viewset, view.request)
Juango.get_queryset(req::Request) = Juango.get_queryset(view_ctx(req))
"""
    filter_queryset(req, qs) / filter_queryset(view, qs)

DRF's GenericAPIView.filter_queryset: the view's `filter_queryset` and filter backends (search, ordering, filterset, your own).
"""
filter_queryset(view::ViewContext, qs) = apply_filters(view.viewset, qs, view.request)
filter_queryset(req::Request, qs) = filter_queryset(view_ctx(req), qs)

lookup_kwarg(vs::ViewSet) = something(vs.lookup_url_kwarg, vs.lookup)
"The URL's lookup value (`{pk}`, or the view's `lookup_url_kwarg`) as text, or `nothing`."
lookup_value(view::ViewContext) = (v = get(view.kwargs, lookup_kwarg(view.viewset), nothing); v === nothing ? nothing : string(v))
"""
    get_object(req) / get_object(view)

DRF's GenericAPIView.get_object: the object the URL names (its `lookup` field matching the URL's `lookup_url_kwarg`, in
the filtered queryset), or the view's own `get_object = view -> obj`; 404 when there's none. Its object permissions are
checked.
"""
function get_object(view::ViewContext)
    vs = view.viewset
    obj = if vs.get_object !== nothing
        vs.get_object(view)
    else
        k = lookup_kwarg(vs)
        haskey(view.kwargs, k) || throw(Juango.ImproperlyConfigured(
            "Expected view $(viewset_label(vs)) to be called with a URL keyword argument named \"$k\". Fix your URL conf, or set the " *
            "`lookup_url_kwarg` attribute on the view correctly."))
        o = find_object(vs, view.request, string(view.kwargs[k]))
        o === nothing && throw(NotFound("No $(object_name(vs, view.request)) matches the given query."))
        o
    end
    check_object_permissions(vs, view.permissions, view.request, view, obj, view.schemes)
    obj
end
get_object(req::Request) = get_object(view_ctx(req))
"The model's name, as Django's get_object_or_404 says it (its object_name)."
function object_name(vs::ViewSet, req)
    T = vs.model !== nothing ? vs.model : vs.queryset isa QuerySet ? model_of(vs.queryset) : nothing
    T === nothing ? "object" : string(nameof(T))
end

"(DRF's get_serializer_class) The view's serializer for its action."
function serializer_class(view::ViewContext)
    vs = view.viewset
    s = vs.get_serializer === nothing ? vs.serializer : vs.get_serializer(view.request, view.action)
    s === nothing && throw(Juango.ImproperlyConfigured(
        "'$(viewset_label(vs))' should either include a `serializer`, or a `get_serializer = (req, action) -> serializer`."))
    s
end
"(DRF's get_serializer_context) The request, the view and the URL's format."
serializer_context(view::ViewContext) = Dict{Symbol,Any}(:request => view.request, :view => view, :format => get(view.kwargs, :format, nothing))
"""
    get_serializer(req, instance = nothing; data, partial, many, context) / get_serializer(view, ...)

DRF's GenericAPIView.get_serializer: the view's serializer for its action, bound with the request, the view and the
format in its context (`context` adds to them).
"""
function get_serializer(view::ViewContext, instance = nothing; context = nothing, kw...)
    s = serializer_class(view)
    ctx = serializer_context(view)
    context === nothing || for (k, v) in pairs(context)
        ctx[Symbol(k)] = v
    end
    s(instance; context = ctx, kw...)
end
get_serializer(req::Request, instance = nothing; kw...) = get_serializer(view_ctx(req), instance; kw...)
"""
    view_pagination(req) / view_pagination(view)

The pagination paging this request (DRF's `view.paginator`): the view's `pagination` (else the
`DEFAULT_PAGINATION_CLASS` setting's), one per request, or `nothing` when the view doesn't paginate.
"""
function view_pagination(view::ViewContext)
    get!(view.request.meta, :drf_paginator) do
        pg = viewset_pagination(view.viewset)
        pg === nothing ? nothing : fresh_pagination(pg)
    end
end
view_pagination(req::Request) = view_pagination(view_ctx(req))
"""
    paginate_queryset(req, qs) -> the page's rows, or nothing / paginate_queryset(view, qs)

DRF's GenericAPIView.paginate_queryset: the page the request asks for, by the view's pagination (404 for a page that
isn't there), or `nothing` when the view doesn't paginate. `get_paginated_response(req, data)` then answers with it.
(`paginate_queryset(pagination, qs, req, view = nothing)` is the pagination's own.)
"""
function paginate_queryset(view::ViewContext, qs)
    pg = view_pagination(view)
    pg === nothing && return nothing
    paginate_queryset(pg, qs, view.request, view)
end
paginate_queryset(req::Request, qs) = paginate_queryset(view_ctx(req), qs)
"""
    get_paginated_response(req, data) / get_paginated_response(view, data)

DRF's get_paginated_response: the pagination's answer for the page `paginate_queryset` took (`{"count", "next",
"previous", "results" => data}` for page numbers).
"""
function get_paginated_response(view::ViewContext, data)
    pg = get(view.request.meta, :drf_paginator, nothing)
    pg === nothing && throw(ArgumentError("get_paginated_response: call paginate_queryset first"))
    get_paginated_response(pg, data)
end
get_paginated_response(req::Request, data) = get_paginated_response(view_ctx(req), data)

"""
    request_data(req)

The request's body as data (DRF's `request.data`): JSON, or a form's fields and files, by the API's parsers (415 for a
Content-Type none of them reads, 400 for a body that doesn't parse). Read once and kept. A request without a body gives
the `DEFAULT_MISSING_DATA` setting, `nothing` by default (so a serializer answers "No data provided"), unless its
Content-Type is a form's: then an empty Dict, as DRF's.
"""
function request_data(req)
    get!(req.meta, :drf_data) do
        v = current_view(req)
        s = v isa ViewContext ? (try serializer_class(v) catch e; e isa Juango.ImproperlyConfigured || rethrow(); nothing end) : nothing
        drf_body(req, s isa ModelSerializer ? s : nothing)
    end
end
"`query_params(req)`: the query string's parameters (DRF's `request.query_params`, Django's `request.GET`)."
query_params(req) = req.GET
"""
The request's data (DRF's parsers: the API's `parsers`, else the `DEFAULT_PARSER_CLASSES` setting, by default JSON
and forms, urlencoded or multipart with their files), else 415 (`UnsupportedMediaType`). A body without a
Content-Type is read as JSON when JSON is parsed. `ser` makes a form's single values lists for many-to-many fields.
"""
function drf_body(req, ser = nothing)
    ct = lowercase(something(header(req, "content-type", nothing), ""))
    parsers = request_parsers(req)
    form = startswith(ct, "application/x-www-form-urlencoded") || startswith(ct, "multipart/form-data")
    # (no body: DEFAULT_MISSING_DATA, `nothing` by default, unless the request says it's a form: then no fields, DRF's)
    isempty(req.body) && !form && return deepcopy(api_setting(:DEFAULT_MISSING_DATA))
    # (a body without a Content-Type is read as JSON, when JSON is parsed; else the negotiation picks the parser)
    p = if isempty(ct)
        i = findfirst(p -> p isa JSONParser, parsers)
        i === nothing ? nothing : parsers[i]
    else
        select_parser(request_negotiation(req), req, parsers)
    end
    if p === nothing
        isempty(req.body) && return Dict{String,Any}()
        throw(UnsupportedMediaType(first(split(ct, ';'))))
    end
    drf_parse(p, req, ser)
end
"The parsers of the API serving the request, else the DEFAULT_PARSER_CLASSES setting's."
request_parsers(req) = (p = get(req.meta, :drf_parsers, nothing); p === nothing ? api_setting(:DEFAULT_PARSER_CLASSES) : p)

"""
    API(...; parsers = [JSONParser(), FormParser(), MultiPartParser()])

How a request's body is read (DRF's parsers; the `DEFAULT_PARSER_CLASSES` setting, these three by default): by its
Content-Type, else 415. A parser of your own subtypes `BaseParser` and defines `parser_media_type(p)` (`"text/csv"`)
and `parse_request(p, req)`, which returns the data (throw `ParseError("...")` for a bad body).
"""
abstract type BaseParser end
"""
`JSONParser(; strict = <STRICT_JSON>)`: JSON bodies; `strict = false` (or the `STRICT_JSON = false` setting) takes
`NaN`, `Infinity` and `-Infinity`, as DRF's.
"""
Base.@kwdef struct JSONParser <: BaseParser
    strict::Union{Nothing,Bool} = nothing
end
struct FormParser <: BaseParser end
struct MultiPartParser <: BaseParser end
parser_media_type(::JSONParser) = "application/json"
parser_media_type(::FormParser) = "application/x-www-form-urlencoded"
parser_media_type(::MultiPartParser) = "multipart/form-data"
parse_request(p::BaseParser, req) = drf_parse(p, req, nothing)
drf_parse(p::BaseParser, req, ser) = parse_request(p, req)
function drf_parse(p::JSONParser, req, ser)
    isempty(req.body) && return Dict{String,Any}()
    try JSON.parse(String(copy(req.body)); allownan = !something(p.strict, api_setting(:STRICT_JSON))) catch e; throw(ParseError("JSON parse error - $(strip(first(split(sprint(showerror, e), '\n'))))")) end
end
drf_parse(::Union{FormParser,MultiPartParser}, req, ser) = form_body(req, ser)

"""
    FileUploadParser()

DRF's FileUploadParser: the raw body is one file, `request_data(req)["file"]` (an `UploadedFile`), named by the URL's
`filename` argument (`"upload/{filename}"`), else the `Content-Disposition` header's `filename` (or RFC 8187's
`filename*`), else a 400 (`ParseError`). It takes any Content-Type, so it goes last in a list of parsers.
"""
struct FileUploadParser <: BaseParser end
parser_media_type(::FileUploadParser) = "*/*"
"`get_filename(FileUploadParser(), req)`: the upload's name (the URL's `filename`, else Content-Disposition's), or `nothing`."
function get_filename(::FileUploadParser, req)
    kw = get(req.meta, :drf_kwargs, Dict{Symbol,Any}())
    haskey(kw, :filename) && return string(kw[:filename])
    cd = something(header(req, "content-disposition", nothing), "")
    plain, star = nothing, nothing
    for part in split(cd, ';')[2:end]
        occursin('=', part) || continue
        k, v = strip.(split(part, '='; limit = 2))
        k = lowercase(k)
        v = length(v) >= 2 && startswith(v, '"') && endswith(v, '"') ? v[2:end-1] : v
        if k == "filename*"
            bits = split(v, '\''; limit = 3)
            length(bits) == 3 && (star = Juango.percent_decode(bits[3]))
        elseif k == "filename"
            plain = String(v)
        end
    end
    n = something(star, plain, Some(nothing))
    n === nothing || isempty(n) ? nothing : String(n)
end
function parse_request(p::FileUploadParser, req)
    name = get_filename(p, req)
    name === nothing && throw(ParseError("Missing filename. Request should include a Content-Disposition header with a filename parameter."))
    ct = something(header(req, "content-type", nothing), "application/octet-stream")
    mt = Juango.MediaType(ct)
    cs = findfirst(x -> x.first == "charset", mt.params)
    body = copy(req.body)
    Dict{String,Any}("file" => Juango.UploadedFile(basename(name), string(mt.main_type, "/", mt.sub_type), body, nothing, length(body),
                                                   cs === nothing ? nothing : mt.params[cs].second, Dict{String,String}()))
end
"Whether a parser reads a Content-Type (JSON's takes any `...json` type, as `application/vnd.api+json`)."
parser_accepts(p::BaseParser, ct) = (mt = lowercase(parser_media_type(p)); media_match(mt, first(split(ct, ';'))) ||
                                     startswith(ct, mt) || (p isa JSONParser && occursin("json", ct)))
"A form's fields and files (as `drf_body` gives them)."
function form_body(req, ser)
    d = Dict{String,Any}()
    # (req.POST is only a POST's form, as Django's: a PUT's or PATCH's is parsed here, as DRF's parsers do; a form
    # the browsable API sent as a POST standing in for a PUT was read into req.POST already)
    post, files = req.method == "POST" || get(req.meta, :drf_method_override, false) ? (req.POST, req.FILES) :
                  Juango.parse_form_body(req)
    for k in keys(post)
        k in ("_method", "csrfmiddlewaretoken") && continue          # (the browsable API's form override, CSRF)
        vals = getlist(post, k)
        # (the m2m fields' names compared as text: a Symbol made of each key would never be freed)
        many = ser !== nothing && any(f -> string(f.name) == k, modelmeta(concrete_model(ser.model)).m2m)
        d[k] = many || length(vals) > 1 ? collect(Any, vals) : first(vals)
    end
    for k in keys(files)
        vs = getlist(files, k)
        isempty(vs) || (d[string(k)] = length(vs) == 1 ? first(vs) : collect(Any, vs))
    end
    d
end

# (DRF's mixins: the actions a model viewset or generic view does by itself)
function list_view(view::ViewContext)
    qs = filter_queryset(view, Juango.get_queryset(view))
    page = paginate_queryset(view, qs)
    page === nothing && return drf_json(get_serializer(view, qs; many = true).data)
    get_paginated_response(view, get_serializer(view, page; many = true).data)
end
function create_view(view::ViewContext)
    req = view.request
    ser = get_serializer(view; data = request_data(req))
    is_valid(ser) || return drf_json(ser.errors, 400)
    vs = view.viewset
    vs.perform_create === nothing ? save!(ser) : vs.perform_create(ser, req)
    drf_json(ser.data, 201)
end
function update_view(view::ViewContext; partial::Bool)
    req = view.request
    ser = get_serializer(view, get_object(view); data = request_data(req), partial = partial)
    is_valid(ser) || return drf_json(ser.errors, 400)
    vs = view.viewset
    vs.perform_update === nothing ? save!(ser) : vs.perform_update(ser, req)
    drf_json(ser.data)
end
function destroy_view(view::ViewContext)
    obj = get_object(view)
    vs = view.viewset
    vs.perform_destroy === nothing ? delete!(obj) : vs.perform_destroy(obj, view.request)
    HttpResponse(""; status = 204)
end
function default_action(view::ViewContext, action::Symbol)
    action === :list && return list_view(view)
    action === :create && return create_view(view)
    action === :retrieve && return drf_json(get_serializer(view, get_object(view)).data)
    action === :update && return update_view(view; partial = false)
    action === :partial_update && return update_view(view; partial = true)
    action === :destroy && return destroy_view(view)
    throw(MethodNotAllowed(view.request.method))
end
action_result(x) = x isa HttpResponse ? x : drf_json(to_api_json(x))

"""
Run one of a viewset's actions for a request (DRF's ViewSetMixin and APIView.initial): the view (`current_view(req)`),
authentication, permissions and throttles, then the action's handler of its own, else the built-in one. `ea` is an
extra action (`action!`).
"""
function viewset_call(api, vs::ViewSet, req, action::Symbol, ea::Union{Nothing,ExtraAction} = nothing)
    kwargs = get(req.meta, :drf_kwargs, Dict{Symbol,Any}())
    schemes = viewset_schemes(vs, api)
    perms = ea === nothing || ea.permissions === nothing ? viewset_permissions(vs, api) : ea.permissions
    view = ViewContext(vs, action, req, kwargs, api, collect(Any, perms), collect(Any, schemes))
    req.meta[:drf_view] = view
    viewset_authenticate(req, schemes)
    check_permissions(vs, perms, req, view, schemes)
    check_throttles(ea === nothing || ea.throttles === nothing ? viewset_throttles(vs, api) : ea.throttles, req, view)
    if ea !== nothing
        ea.detail || return action_result(ea.handler(req))
        return action_result(ea.handler(req, vs.model === nothing && vs.queryset === nothing && vs.get_object === nothing ?
                                             lookup_value(view) : get_object(view)))
    end
    h = get(vs.handlers, action, nothing)
    h === nothing && return default_action(view, action)
    action in DETAIL_ACTIONS && return action_result(h(req, lookup_value(view)))
    action in VIEWSET_ACTIONS && return action_result(h(req))
    # (a generic view's method handler: DRF's get(self, request, *args, **kwargs))
    action_result(isempty(kwargs) ? h(req) : h(req; kwargs...))
end

"""
    add_viewset!(api, prefix, viewset; tags = [prefix], basename = <the viewset's>, decorators = [])

Mount a viewset's routes on an API (DRF's router): `prefix` (list, create; named `"<basename>-list"`), `prefix/{pk}`
(retrieve, update, partial update, destroy; `"<basename>-detail"`) and its extra actions (`"<basename>-<url_name>"`),
with a trailing slash when the API has `trailing_slash = true`. `basename` is the viewset's, else its model's name in
lower case (DRF's `queryset.model._meta.object_name.lower()`); a `ViewSet` without a model needs one. The API's `auth`
(unless the viewset has its own `authentication`: see `BaseAuthentication`) and CSRF setting apply, the routes are in its
OpenAPI document, and the API root (`api_urls(api)`'s empty path) lists the prefixes.
`decorators` wrap each of its routes as view decorators wrap a view (`[v -> cache_page(v; timeout = 60)]`, DRF's
`method_decorator` on a viewset's methods); an action's own (`action!(...; decorators)`) go inside them.
"""
function add_viewset!(api::API, prefix::AbstractString, vs::ViewSet; tags = [strip(string(prefix), '/')], basename = nothing,
                      decorators = Any[])
    pfx = String(strip(string(prefix), '/'))
    pre = "/" * pfx
    bn = viewset_basename(vs, basename)
    # (DRF's router: one viewset per basename, else their URLs' names would clash)
    any(rt -> rt.name in ("$bn-list", "$bn-detail"), api.routes) && throw(Juango.ImproperlyConfigured(
        "Router with basename \"$bn\" is already registered. Please provide a unique basename for viewset \"$vs\""))
    sl = api.trailing_slash ? "/" : ""
    lk = lookup_kwarg(vs)
    dpath = pre * "/{" * string(lk) * "}"
    regexes = vs.lookup_value_regex === nothing ? Dict{Symbol,String}() : Dict{Symbol,String}(lk => vs.lookup_value_regex)
    schema = listschema = nothing
    if vs.model !== nothing && vs.serializer isa ModelSerializer
        schema = ModelSchema(vs.model; fields = [n for n in vs.serializer.fields if !(n in vs.serializer.write_only) &&
                                                 (n in (:id, :pk) || findfield(modelmeta(vs.model), n) !== nothing)])
        listschema = ModelSchema(schema.model, schema.fields, true)
    end
    tg = String[string(t) for t in tags]
    pkparam = [APIParam(lk, String, :path, NO_ARG_DEFAULT)]
    route(m, p, h, params, status, resp, summary, nm, decs = collect(Any, decorators); view = nothing) =
        push!(api.routes, APIRoute(m, p, h, params, status, resp, ViewSetAuth(vs, api), summary, tg, nothing, nothing, nm,
                                   params === pkparam ? regexes : Dict{Symbol,String}(), decs, view))
    name = vs.model === nothing ? bn : modelmeta(vs.model).verbose_name
    acts = vs.actions
    listp, detailp = pre * sl, dpath * sl
    :list in acts && route("GET", listp, req -> viewset_call(api, vs, req, :list), APIParam[], 200, listschema, "List $(name)s", "$bn-list";
                           view = (vs, :list, nothing))
    :create in acts && route("POST", listp, req -> viewset_call(api, vs, req, :create), APIParam[], 201, schema, "Create a $name", "$bn-list";
                             view = (vs, :create, nothing))
    # (extra actions before the object routes, so `prefix/total` isn't taken for an object's key)
    for ea in vs.extra
        act = Symbol(ea.name)
        for m in ea.methods
            if ea.detail
                route(m, dpath * "/" * ea.url_path * sl, (req, raw) -> viewset_call(api, vs, req, act, ea), pkparam, 200, nothing, ea.name,
                      "$bn-$(ea.url_name)", vcat(collect(Any, decorators), ea.decorators); view = (vs, act, ea))
            else
                route(m, pre * "/" * ea.url_path * sl, req -> viewset_call(api, vs, req, act, ea), APIParam[], 200, nothing, ea.name,
                      "$bn-$(ea.url_name)", vcat(collect(Any, decorators), ea.decorators); view = (vs, act, ea))
            end
        end
    end
    for (a, m, st, verb) in ((:retrieve, "GET", 200, "Get"), (:update, "PUT", 200, "Replace"), (:partial_update, "PATCH", 200, "Change"),
                             (:destroy, "DELETE", 204, "Delete"))
        a in acts && route(m, detailp, (req, raw) -> viewset_call(api, vs, req, a), pkparam, st, a === :destroy ? nothing : schema,
                           "$verb a $name", "$bn-detail"; view = (vs, a, nothing))
    end
    (:list in acts || :create in acts) && push!(api_roots!(api), pfx => pfx * sl)
    VIEWSET_BASENAMES[(api, vs)] = bn
    meta = get!(API_META, api, Dict{String,Any}())
    meta[listp] = (vs, :list)
    meta[detailp] = (vs, :detail)
    api
end
"A viewset's basename (DRF's router: the model's name in lower case when it isn't given)."
function viewset_basename(vs::ViewSet, basename)
    basename === nothing || return string(basename)
    vs.basename === nothing || return vs.basename
    T = vs.model !== nothing ? vs.model : vs.queryset isa QuerySet ? model_of(vs.queryset) : nothing
    T === nothing && throw(ArgumentError("`basename` argument not specified, and could not automatically determine the name from the " *
                                         "viewset, as it does not have a `.queryset` attribute."))
    lowercase(string(nameof(T)))
end

"""
A viewset route's `auth`: the viewset authenticates (DRF's way: no credentials is anonymous), with its own
`authentication`, else the `auth` of the API it was mounted on, else DRF's defaults.
"""
struct ViewSetAuth
    viewset::ViewSet
    api::API
end
viewset_schemes(vs::ViewSet, api::API) = vs.authentication !== nothing ? vs.authentication :
                                         api.auth === nothing ? default_schemes() : auth_schemes(api.auth)
"The schemes a route authenticates with (none for a public typed route)."
function route_schemes(api, rt)
    a = rt.auth === :inherit ? api.auth : rt.auth
    a isa ViewSetAuth ? viewset_schemes(a.viewset, a.api) : auth_schemes(a)
end

"The viewsets mounted on an API, for its root view: prefix => the list's path."
const API_ROOTS = IdDict{API,Vector{Pair{String,String}}}()
api_roots!(api::API) = get!(API_ROOTS, api, Pair{String,String}[])

# --- generic views (DRF's generics) --------------------------------------------------------------------------

"""
    ListAPIView(Model; serializer, queryset, ...)                 # GET: list
    CreateAPIView(Model; ...)                                     # POST: create
    ListCreateAPIView(Model; ...)                                 # GET, POST
    RetrieveAPIView(Model; ...)                                   # GET: retrieve
    UpdateAPIView(Model; ...)                                     # PUT, PATCH
    DestroyAPIView(Model; ...)                                    # DELETE
    RetrieveUpdateAPIView(Model; ...), RetrieveDestroyAPIView(Model; ...), RetrieveUpdateDestroyAPIView(Model; ...)
    GenericAPIView(Model; get = req -> ..., post = req -> ..., ...)   # methods of your own
    GenericAPIView(; get = req -> ..., ...)                          # no model (DRF's APIView)

DRF's generic views: Juango views for `urlpatterns` (`path("samples/", ListCreateAPIView(Sample; serializer = S))`,
`path("samples/<int:pk>/", RetrieveUpdateDestroyAPIView(Sample; serializer = S))`), the model given or taken from a
`queryset`. They take `ModelViewSet`'s options (`queryset`, `serializer`, `get_serializer`, `lookup`,
`lookup_url_kwarg`, `get_object`, `filter_queryset`, `filter_backends`, `pagination`, `permissions`, `authentication`,
`throttles`, `perform_create`, ...; an action of your own as `list = req -> ...`, `retrieve = (req, pk) -> ...`), a
method of your own (`get`, `post`, `put`, `patch`, `delete`: `req -> ...`, given the URL's arguments as keywords when it
has any), and an API's `renderers`, `parsers`, `versioning`, `exception_handler` and `csrf` (else the `REST_FRAMEWORK`
settings'). A method the view hasn't got is 405; an object view's object is found by the URL's `pk` (or
`lookup_url_kwarg`). In a handler, `get_object(req)`, `get_serializer(req, ...)` and the other GenericAPIView methods work
as in a viewset's.
"""
struct GenericAPIView
    viewset::ViewSet
    api::API
    routes::Vector{APIRoute}
    kind::Symbol                                      # :list (a collection's URL) or :detail (an object's)
end
Base.show(io::IO, v::GenericAPIView) = print(io, v.viewset.label, v.viewset.model === nothing ? "()" : "($(nameof(v.viewset.model)))")
(v::GenericAPIView)(req::Request; kw...) = api_dispatch(v.api, v.routes, req, Dict{Symbol,Any}(kw), "")

const GENERIC_METHODS = (:get => "GET", :post => "POST", :put => "PUT", :patch => "PATCH", :delete => "DELETE")
const GENERIC_ACTION_METHODS = Dict(:list => ("GET" => :list, "POST" => :create),
                                    :detail => ("GET" => :retrieve, "PUT" => :update, "PATCH" => :partial_update, "DELETE" => :destroy))
function make_generic_view(@nospecialize(T), label::String, kind::Symbol, actions; get = nothing, post = nothing, put = nothing,
                           patch = nothing, delete = nothing, renderers = nothing, parsers = nothing, versioning = nothing,
                           content_negotiation = nothing, metadata = nothing, exception_handler = nothing, csrf::Bool = false,
                           detail::Bool = kind === :detail, kw...)
    kind = detail ? :detail : :list
    vs = make_viewset(T, label; actions, kw...)
    own = Dict{String,Any}()
    for ((k, m), h) in zip(GENERIC_METHODS, (get, post, put, patch, delete))
        h === nothing && continue
        vs.handlers[k] = h
        own[m] = k
    end
    api = API(; title = label, renderers, parsers, versioning, content_negotiation, metadata, exception_handler, csrf, docs = false)
    routes = APIRoute[]
    for (m, a) in GENERIC_ACTION_METHODS[kind]
        haskey(own, m) || !(a in vs.actions) || (own[m] = a)
    end
    for (_, m) in GENERIC_METHODS
        haskey(own, m) || continue
        a = own[m]
        push!(routes, APIRoute(m, "", req -> viewset_call(api, vs, req, a), APIParam[], 200, nothing, ViewSetAuth(vs, api), label,
                               String[], nothing, nothing, nothing, Dict{Symbol,String}(), Any[], (vs, a, nothing)))
    end
    isempty(routes) && throw(ArgumentError("$label: no method to answer: give it actions or a handler (get = req -> ...)"))
    get!(API_META, api, Dict{String,Any}())[""] = (vs, kind)
    v = GenericAPIView(vs, api, routes, kind)
    csrf || csrf_exempt(v)
    v
end
GenericAPIView(T::Type; kw...) = make_generic_view(T, "GenericAPIView", :list, Symbol[]; kw...)
GenericAPIView(; kw...) = make_generic_view(nothing, "GenericAPIView", :list, Symbol[]; kw...)
for (name, kind, acts) in ((:ListAPIView, :list, [:list]), (:CreateAPIView, :list, [:create]), (:ListCreateAPIView, :list, [:list, :create]),
                           (:RetrieveAPIView, :detail, [:retrieve]), (:UpdateAPIView, :detail, [:update, :partial_update]),
                           (:DestroyAPIView, :detail, [:destroy]), (:RetrieveUpdateAPIView, :detail, [:retrieve, :update, :partial_update]),
                           (:RetrieveDestroyAPIView, :detail, [:retrieve, :destroy]),
                           (:RetrieveUpdateDestroyAPIView, :detail, [:retrieve, :update, :partial_update, :destroy]))
    @eval begin
        $name(T::Type; kw...) = make_generic_view(T, $(string(name)), $(QuoteNode(kind)), $acts; kw...)
        $name(; kw...) = make_generic_view(nothing, $(string(name)), $(QuoteNode(kind)), $acts; kw...)
        @doc $("    $name(Model; serializer, ...)\n\nDRF's $name: see `GenericAPIView`.") $name
    end
end

# --- token authentication (DRF's rest_framework.authtoken) ---------------------------------------------------
#
#     INSTALLED_APPS = [..., "juangorest.authtoken"]             # then migrate
#     api = API(title = "Lab API", auth = token_auth)            # Authorization: Token 9944b09199c62bcf9418ad846dd0e4bbdfc6ee4b
#     urlpatterns = [path("api/", api_urls(api)), path("api-token-auth/", obtain_auth_token)]
#
# One token per user (`get_or_create_token(user)`, or `manage.jl drf_create_token alice`), kept in the
# database and listed in the admin.

"A new token key: 40 hex digits from the system's random source."
generate_token_key() = bytes2hex(rand(RandomDevice(), UInt8, 20))

@model struct AuthToken
    key = CharField(max_length = 40, unique = true, default = generate_token_key, editable = false)
    user = OneToOneField(USER_MODEL; on_delete = :CASCADE, related_name = "auth_token")
    created = DateTimeField(auto_now_add = true)
    Meta(table = "juango_authtoken_token", app_label = "authtoken", verbose_name = "token", verbose_name_plural = "tokens")
end
Base.show(io::IO, t::AuthToken) = print(io, t.key)

"The user's token, made the first time it's asked for."
function get_or_create_token(@nospecialize(user))
    require_app("authtoken", "get_or_create_token")
    t = first(filter(AuthToken; user = user))
    t === nothing ? create(AuthToken; user = user) : t
end

"""
    auth = token_auth              # Authorization: Token <key>
    auth = token_auth("Bearer")    # another keyword

The typed API's `auth` for DRF's TokenAuthentication: the active user whose token the header names
(`token_auth` is `TokenAuthentication()`, `token_auth("Bearer")` is `TokenAuthentication(keyword = "Bearer")`).
A bad token is a 401 ("Invalid token.", "User inactive or deleted."); `request_auth(req)` is the token.
"""
token_auth(keyword::AbstractString) = TokenAuthentication(; keyword = String(keyword))
token_auth(req::Request) = (r = authenticate_request(TokenAuthentication(), req); r === nothing ? nothing : r[1])
as_scheme(::typeof(token_auth)) = TokenAuthentication()

"""
    path("api-token-auth/", obtain_auth_token)

DRF's obtain_auth_token: POST `username` and `password` (JSON or a form), get `{"token": "<key>"}`,
or 400 with the errors. CSRF-exempt while the app is installed.
"""
function obtain_auth_token(req::Request)
    req.method == "POST" || return drf_json(Dict("detail" => "Method \"$(req.method)\" not allowed."), 405)
    req.meta[:sensitive_post_parameters] = :all     # (sensitive_post_parameters(), set here: schemas.jl knows the view by identity)
    guarded(req) do
        d = drf_body(req)
        d isa AbstractDict || return drf_json(Dict(string(api_setting(:NON_FIELD_ERRORS_KEY)) => [d === nothing ? "No data provided" :
                                                     "Invalid data. Expected a dictionary, but got $(json_type_name(d))."]), 400)
        errs = Dict{String,Any}()
        for k in ("username", "password")
            v = get(d, k, nothing)
            v isa AbstractString && !isempty(v) || (errs[k] = [v === nothing ? "This field is required." : "This field may not be blank."])
        end
        isempty(errs) || return drf_json(errs, 400)
        u = authenticate(req; username = d["username"], password = d["password"])
        u === nothing && return drf_json(Dict(string(api_setting(:NON_FIELD_ERRORS_KEY)) => ["Unable to log in with provided credentials."]), 400)
        drf_json(Dict("token" => get_or_create_token(u).key))
    end
end

const AUTHTOKEN_APP = App("authtoken"; name = "juangorest.authtoken", verbose_name = "Auth Token", requires = ["auth"],
                          path = dirname(@__DIR__), ready = function ()       # (its migrations: ../migrations)
    csrf_exempt(obtain_auth_token)
    is_installed("admin") && !Admin.is_registered(AuthToken) &&
        Admin.register!(AuthToken; list_display = [:key, :user, :created], search_fields = ["user__username"])
    register_command!("drf_create_token"; help = "Create a DRF Token for a given user",
                      arguments = [arg("username"), arg("-r", "--reset"; action = :store_true, help = "Reset existing User token and create a new one")]) do opts
        U = get_user_model()
        u = first(filter(U, Q(Symbol(username_field(U)) => opts.username)))
        u === nothing && throw(CommandError("Cannot create the Token for user $(opts.username): user does not exist"))
        opts.reset && delete!(filter(AuthToken; user = u))
        println(cmd_stdout(), "Generated token ", get_or_create_token(u).key, " for user ", opts.username)
    end
end)

# --- versioning ----------------------------------------------------------------------------------------------

"""
    API(...; versioning = URLPathVersioning(allowed = ["v1", "v2"], default = "v1"))   # path("api/<str:version>/", api_urls(api))
    API(...; versioning = NamespaceVersioning(allowed = ["v1", "v2"]))                 # path("v1/", api_urls(api; namespace = "v1"))
    API(...; versioning = HostNameVersioning(allowed = ["v1", "v2"]))                  # v1.example.com
    API(...; versioning = AcceptHeaderVersioning(allowed = ["1.0", "2.0"]))            # Accept: application/json; version=2.0
    API(...; versioning = QueryParameterVersioning(allowed = ["1", "2"]))              # ?version=2

DRF's versioning schemes: `api_version(req)` is the request's version (`default` when it names none).
A version not `allowed` answers 404 (406 for the Accept header). `param` renames the URL argument
or query parameter. Left out, `allowed`, `default` and `param` are the `ALLOWED_VERSIONS`, `DEFAULT_VERSION` and
`VERSION_PARAM` settings; an API without `versioning` takes the `DEFAULT_VERSIONING_CLASS` setting's. `NamespaceVersioning`
takes the version from the URL namespace the request was resolved in (the first of nested ones that's allowed),
`HostNameVersioning` from the host's first label (`hostname_regex`, DRF's `^([a-zA-Z0-9]+)\\.[a-zA-Z0-9]+\\.[a-zA-Z0-9]+\$`).
`api_reverse` and hyperlinks reverse URLs in the request's version (its namespace, URL argument or query parameter).
"""
Base.@kwdef struct URLPathVersioning
    allowed::Union{Nothing,Vector{String}} = nothing
    default::Union{Nothing,String} = nothing
    param::Union{Nothing,String} = nothing
end
Base.@kwdef struct NamespaceVersioning
    allowed::Union{Nothing,Vector{String}} = nothing
    default::Union{Nothing,String} = nothing
    param::Union{Nothing,String} = nothing
end
Base.@kwdef struct HostNameVersioning
    allowed::Union{Nothing,Vector{String}} = nothing
    default::Union{Nothing,String} = nothing
    param::Union{Nothing,String} = nothing
    hostname_regex::Regex = r"^([a-zA-Z0-9]+)\.[a-zA-Z0-9]+\.[a-zA-Z0-9]+$"
end
Base.@kwdef struct AcceptHeaderVersioning
    allowed::Union{Nothing,Vector{String}} = nothing
    default::Union{Nothing,String} = nothing
    param::Union{Nothing,String} = nothing
end
Base.@kwdef struct QueryParameterVersioning
    allowed::Union{Nothing,Vector{String}} = nothing
    default::Union{Nothing,String} = nothing
    param::Union{Nothing,String} = nothing
end
version_param(v) = v.param === nothing ? string(api_setting(:VERSION_PARAM)) : v.param
version_default(v) = v.default === nothing ? (d = api_setting(:DEFAULT_VERSION); d === nothing ? nothing : string(d)) : v.default
version_allowed_list(v) = v.allowed === nothing ? (a = api_setting(:ALLOWED_VERSIONS); a === nothing ? nothing : String[string(x) for x in a]) : v.allowed
"The request's API version (its API's `versioning`), or `nothing`."
api_version(req) = get(req.meta, :api_version, nothing)

version_allowed(v, x) = (a = version_allowed_list(v); a === nothing || x == version_default(v) || x in a)
"The Accept header's media types, most wanted first: (type, params) with q > 0."
function accept_types(req)
    out = Tuple{String,Dict{String,String},Float64}[]
    for part in split(something(header(req, "accept", nothing), ""), ',')
        bits = strip.(split(part, ';'))
        isempty(bits[1]) && continue
        params = Dict{String,String}()
        for b in bits[2:end]
            occursin('=', b) || continue
            k, v = split(b, '='; limit = 2)
            params[lowercase(strip(k))] = strip(strip(v), '"')
        end
        q = something(tryparse(Float64, get(params, "q", "1")), 1.0)
        q > 0 && push!(out, (lowercase(bits[1]), params, q))
    end
    sort!(out; by = t -> -t[3])                                      # (stable: equal q keep their order)
    [(t[1], t[2]) for t in out]
end
determine_version(::Nothing, req, pathvals) = nothing
function determine_version(v::URLPathVersioning, req, pathvals)
    x = get(pathvals, Symbol(version_param(v)), nothing)
    x = x === nothing ? version_default(v) : string(x)
    version_allowed(v, x) || throw(NotFound("Invalid version in URL path."))
    x
end
function determine_version(v::QueryParameterVersioning, req, pathvals)
    raw = get(req.GET, version_param(v), nothing)
    x = raw === nothing ? version_default(v) : string(raw)
    version_allowed(v, x) || throw(NotFound("Invalid version in query parameter."))
    x
end
function determine_version(v::NamespaceVersioning, req, pathvals)
    rm = req.resolver_match
    ns = rm === nothing ? nothing : rm.namespace
    (ns === nothing || isempty(ns)) && return version_default(v)
    for x in split(ns, ':')
        version_allowed(v, x) && return String(x)
    end
    throw(NotFound("Invalid version in URL path. Does not match any version namespace."))
end
function determine_version(v::HostNameVersioning, req, pathvals)
    host = first(split(Juango.get_host(req), ':'))
    m = match(v.hostname_regex, host)
    m === nothing && return version_default(v)
    x = String(m[1])
    version_allowed(v, x) || throw(NotFound("Invalid version in hostname."))
    x
end
function determine_version(v::AcceptHeaderVersioning, req, pathvals)
    x = version_default(v)
    p = version_param(v)
    for (_, params) in accept_types(req)
        haskey(params, p) && (x = params[p]; break)
    end
    version_allowed(v, x) || throw(NotAcceptable("Invalid version in \"Accept\" header."))
    x
end

"""
    api_reverse(viewname, request = nothing; args = (), format = nothing, kwargs...)

DRF's `rest_framework.reverse.reverse`: `reverse_url(viewname, args...; kwargs...)` (with `format` as the URL's format
suffix), in the request's version (`NamespaceVersioning`: in its namespace, `URLPathVersioning`: with its URL argument,
`QueryParameterVersioning`: with `?version=`; when that doesn't reverse, without it), and with a request, an absolute
URL that keeps its `?format=`.
"""
function api_reverse(viewname::AbstractString, request = nothing; args = (), format = nothing, kwargs...)
    kw = Dict{Symbol,Any}(kwargs)
    format === nothing || (kw[:format] = format)
    scheme = request === nothing ? nothing : get(request.meta, :api_versioning, nothing)
    version = request === nothing ? nothing : api_version(request)
    url = nothing
    if scheme !== nothing && version !== nothing
        url = try
            versioned_reverse(scheme, String(viewname), args, kw, version)
        catch e
            e isa Juango.NoReverseMatch || rethrow()
            nothing
        end
    end
    url === nothing && (url = reverse_url(String(viewname), args...; kw...))
    request === nothing && return url
    url = build_absolute_uri(request, url)
    # (DRF's preserve_builtin_query_params: the request's ?format=)
    key = string(api_setting(:URL_FORMAT_OVERRIDE))
    f = get(request.GET, key, nothing)
    f isa AbstractString ? url * (occursin('?', url) ? "&" : "?") * urlencode([key => f]) : url
end
versioned_reverse(::Any, name, args, kw, version) = reverse_url(name, args...; kw...)
versioned_reverse(v::URLPathVersioning, name, args, kw, version) = reverse_url(name, args...; merge(kw, Dict(Symbol(version_param(v)) => version))...)
versioned_reverse(v::NamespaceVersioning, name, args, kw, version) = reverse_url(versioned_viewname(v, name, version), args...; kw...)
function versioned_reverse(v::QueryParameterVersioning, name, args, kw, version)
    u = reverse_url(name, args...; kw...)
    u * (occursin('?', u) ? "&" : "?") * urlencode([version_param(v) => version])
end
"(DRF's get_versioned_viewname) A view name in the version's namespace, for NamespaceVersioning."
versioned_viewname(::Any, name, version) = name
versioned_viewname(::NamespaceVersioning, name, version) = string(version) * ":" * name

"""
    reverse_action(req, url_name; args = (), kwargs...)

DRF's ViewSet.reverse_action: the URL of the viewset's route `"<basename>-<url_name>"` (`"list"`, `"detail"`, an extra
action's url_name), in the namespace the request came in, absolute (see `api_reverse`).
"""
function reverse_action(req, url_name::AbstractString; args = (), kwargs...)
    view = view_ctx(req)
    bn = get(VIEWSET_BASENAMES, (view.api, view.viewset), nothing)
    bn === nothing && throw(ArgumentError("reverse_action: the viewset isn't mounted with add_viewset!"))
    name = bn * "-" * url_name
    r = req isa Request ? req : view.request
    ns = r.resolver_match === nothing ? nothing : r.resolver_match.namespace
    ns === nothing || isempty(ns) || (name = ns * ":" * name)
    api_reverse(name, r; args, kwargs...)
end
"The basename each viewset was mounted with, per API (for reverse_action)."
const VIEWSET_BASENAMES = IdDict{Any,String}()

# --- renderers and content negotiation (#543) ----------------------------------------------------------------

"""
    BaseRenderer

How an API's answers are sent (DRF's renderers): `JSONRenderer()`, `BrowsableAPIRenderer()`, `AdminRenderer()`,
`TemplateHTMLRenderer()`, `StaticHTMLRenderer()`, `APIRenderer(media_type, format, (data, req) -> text)`, or one of
your own, a subtype of `BaseRenderer` with `media_type` and `format` fields (and `charset`, `"utf-8"` when it hasn't
one; or methods of `renderer_media_type`, `renderer_format`, `renderer_charset`) that defines

    JuangoREST.render(r::MyRenderer, data, accepted_media_type, renderer_context)   # the body: text or bytes

`renderer_context` has `:request`, `:response`, `:view` (`current_view(req)`), `:kwargs` and `:template_name`. `data` is
what the view answered: the value given to `Response(data)`, else the JSON of its `JsonResponse`, parsed.
"""
abstract type BaseRenderer end
"A renderer's media type (`r.media_type`)."
renderer_media_type(r::BaseRenderer) = string(r.media_type)
"A renderer's format, as `?format=` and format suffixes name it (`r.format`)."
renderer_format(r::BaseRenderer) = (f = r.format; f === nothing ? nothing : string(f))
"A renderer's charset (`r.charset`, else \"utf-8\"; `nothing` for a binary or JSON answer)."
renderer_charset(r::BaseRenderer) = hasfield(typeof(r), :charset) ? r.charset : "utf-8"
render(r::BaseRenderer, data, accepted_media_type = nothing, renderer_context = Dict{Symbol,Any}()) =
    throw(ArgumentError("Renderer class requires .render() to be implemented"))

"""
    APIRenderer(media_type, format, (data, req) -> String)

A renderer from a function (CSV, XML ...): `data` is the answer, as `JSONRenderer` would send it.
"""
struct APIRenderer <: BaseRenderer
    media_type::String
    format::String
    render::Any        # (data, req) -> String
end
render(r::APIRenderer, data, accepted_media_type = nothing, ctx = Dict{Symbol,Any}()) =
    string(r.render(to_api_json(data), get(ctx, :request, nothing)))

"""
    JSONRenderer(; ensure_ascii = !<UNICODE_JSON>, compact = <COMPACT_JSON>, strict = <STRICT_JSON>)

JSON (DRF's JSONRenderer). An Accept header's `indent` (`application/json; indent=4`) indents it; `ensure_ascii`
escapes every character outside ASCII; `compact = false` writes `", "` and `": "` between items; `strict = false` writes
NaN and infinities as `NaN`, `Infinity` and `-Infinity` (strict JSON has none: they're written as null). Left out, they
are the `UNICODE_JSON`, `COMPACT_JSON` and `STRICT_JSON` settings', as DRF's.
"""
Base.@kwdef struct JSONRenderer <: BaseRenderer
    media_type::String = "application/json"
    format::String = "json"
    charset::Union{Nothing,String} = nothing
    ensure_ascii::Union{Nothing,Bool} = nothing          # nothing: !UNICODE_JSON
    compact::Union{Nothing,Bool} = nothing               # nothing: COMPACT_JSON
    strict::Union{Nothing,Bool} = nothing                # nothing: STRICT_JSON
end
renderer_ensure_ascii(r::JSONRenderer) = something(r.ensure_ascii, !api_setting(:UNICODE_JSON))
"An Accept header's `indent=N` (0 to 8), or `nothing`."
function accepted_indent(accepted_media_type)
    accepted_media_type === nothing && return nothing
    i = findfirst(p -> p.first == "indent", Juango.MediaType(accepted_media_type).params)
    i === nothing && return nothing
    n = tryparse(Int, Juango.MediaType(accepted_media_type).params[i].second)
    n === nothing ? nothing : clamp(n, 0, 8)
end
function render(r::JSONRenderer, data, accepted_media_type = nothing, ctx = Dict{Symbol,Any}())
    data === nothing && return ""
    indent = something(accepted_indent(accepted_media_type), get(ctx, :indent, nothing), Some(nothing))
    strict = something(r.strict, api_setting(:STRICT_JSON))
    j = strict ? to_api_json(data) : Base.ScopedValues.with(() -> to_api_json(data), KEEP_NONFINITE => true)
    s = indent !== nothing && indent != 0 ? JSON.json(j; pretty = indent, allownan = !strict) :
        something(r.compact, api_setting(:COMPACT_JSON)) ? JSON.json(j; allownan = !strict) : sprint(long_json, j)
    # (DRF's: U+2028 and U+2029 are escaped, as JavaScript can't have them in strings)
    s = replace(s, " " => "\\u2028", " " => "\\u2029")
    renderer_ensure_ascii(r) ? ascii_json(s) : s
end
"JSON with DRF's long separators (`COMPACT_JSON = false`): `\", \"` between items, `\": \"` after keys."
function long_json(io::IO, x)
    if x isa AbstractDict
        print(io, '{')
        for (i, (k, v)) in enumerate(x)
            i > 1 && print(io, ", ")
            print(io, JSON.json(string(k)), ": ")
            long_json(io, v)
        end
        print(io, '}')
    elseif x isa Union{AbstractVector,Tuple}
        print(io, '[')
        for (i, v) in enumerate(x)
            i > 1 && print(io, ", ")
            long_json(io, v)
        end
        print(io, ']')
    else
        print(io, JSON.json(x; allownan = true))
    end
end
ascii_json(s) = sprint() do io
    for c in s
        if isascii(c)
            print(io, c)
        else
            for u in transcode(UInt16, string(c))
                print(io, "\\u", lpad(string(u; base = 16), 4, '0'))
            end
        end
    end
end

"""
    BrowsableAPIRenderer(; template = nothing)

DRF's browsable API: an HTML page per URL with the answer, its headers, breadcrumbs, the viewset's extra actions,
the page controls, a field-by-field form and a raw-data form for each method the user may use, and links to log in
and out when the project has a URL named `"rest_framework:login"` (or `"login"`). `template` names a template of your
own (DRF's `rest_framework/api.html`), given `content`, `name`, `description`, `request`, `response_headers`,
`allowed_methods`, `breadcrumblist`, `extra_actions`, `paginator`, `forms` and `api_title`.
"""
Base.@kwdef struct BrowsableAPIRenderer <: BaseRenderer
    media_type::String = "text/html"
    format::String = "api"
    charset::String = "utf-8"
    template::Union{Nothing,String} = nothing
end
"""
    AdminRenderer()

DRF's AdminRenderer: the answer as an admin-style HTML page, a table of the rows for a list (each linking to its
`url`, when it has one) and of the fields for an object, with the browsable API's forms.
"""
Base.@kwdef struct AdminRenderer <: BaseRenderer
    media_type::String = "text/html"
    format::String = "admin"
    charset::String = "utf-8"
    template::Union{Nothing,String} = nothing
end
render(r::Union{BrowsableAPIRenderer,AdminRenderer}, data, accepted_media_type = nothing, ctx = Dict{Symbol,Any}()) =
    browsable_page(r, ctx[:api], ctx[:request], ctx[:response], data, ctx[:routes], ctx[:path])

"""
    TemplateHTMLRenderer(; template_name = nothing, exception_template_names = ["%(status_code)s.html", "api_exception.html"])

DRF's TemplateHTMLRenderer: the answer, a dict, as the context of a template, named by `Response(data; template_name)`,
else the renderer's `template_name`. An error answer is rendered with the first of `exception_template_names` there is
(`status_code` added to its context), else as plain text (`"404 Not Found"`).
"""
Base.@kwdef struct TemplateHTMLRenderer <: BaseRenderer
    media_type::String = "text/html"
    format::String = "html"
    charset::String = "utf-8"
    template_name::Union{Nothing,String} = nothing
    exception_template_names::Vector{String} = ["%(status_code)s.html", "api_exception.html"]
end
"""
    StaticHTMLRenderer()

DRF's StaticHTMLRenderer: the answer is the page, a string (`Response(html)`); errors are rendered as
`TemplateHTMLRenderer`'s.
"""
Base.@kwdef struct StaticHTMLRenderer <: BaseRenderer
    media_type::String = "text/html"
    format::String = "html"
    charset::String = "utf-8"
    exception_template_names::Vector{String} = ["%(status_code)s.html", "api_exception.html"]
end
template_exists(name) = try Juango.get_template(name); true catch e; e isa Juango.TemplateDoesNotExist || rethrow(); false end
function exception_page(r, data, ctx)
    resp = ctx[:response]
    names = [replace(n, "%(status_code)s" => string(resp.status)) for n in r.exception_template_names]
    i = findfirst(template_exists, names)
    i === nothing && return "$(resp.status) $(get(STATUS_TEXT, resp.status, ""))"
    c = data isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in data) : Dict{String,Any}("detail" => data)
    c["status_code"] = resp.status
    Juango.render_to_string(names[i], c; request = ctx[:request])
end
function render(r::TemplateHTMLRenderer, data, accepted_media_type = nothing, ctx = Dict{Symbol,Any}())
    ctx[:response].status >= 400 && return exception_page(r, data, ctx)
    name = something(get(ctx, :template_name, nothing), r.template_name, Some(nothing))
    name === nothing && throw(Juango.ImproperlyConfigured(
        "Returned a template response with no `template_name` attribute set on either the view or response"))
    c = data isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in data) : Dict{String,Any}()
    Juango.render_to_string(name, c; request = ctx[:request])
end
render(r::StaticHTMLRenderer, data, accepted_media_type = nothing, ctx = Dict{Symbol,Any}()) =
    ctx[:response].status >= 400 ? exception_page(r, data, ctx) : string(something(data, ""))

"""
    Response(data = nothing; status = 200, template_name = nothing, headers = nothing, content_type = nothing)

DRF's Response: an answer as data, sent by the renderer the request negotiates (JSON by default). `template_name` is
the template `TemplateHTMLRenderer` renders it with; `content_type` replaces the renderer's. It is a `JsonResponse`
(of `data` as JSON) for anything that isn't an API's.
"""
function Response(data = nothing; status::Integer = 200, template_name = nothing, headers = nothing, content_type = nothing)
    r = data === nothing ? HttpResponse(""; status = status) : JsonResponse(to_api_json(data); status = status)
    headers === nothing || for (k, v) in (headers isa AbstractDict ? pairs(headers) : headers)
        setheader!(r, string(k), string(v))
    end
    lock(RESPONSE_INFO_LOCK) do
        RESPONSE_INFO[r] = (data = data, template_name = template_name === nothing ? nothing : string(template_name),
                            content_type = content_type === nothing ? nothing : string(content_type))
    end
    r
end
const RESPONSE_INFO = WeakKeyDict{HttpResponse,Any}()
const RESPONSE_INFO_LOCK = ReentrantLock()
response_info(r::HttpResponse) = lock(() -> get(RESPONSE_INFO, r, nothing), RESPONSE_INFO_LOCK)

"""
    BaseContentNegotiation / DefaultContentNegotiation()

How a request's renderer and parser are picked (DRF's content negotiation; `API(...; content_negotiation)` or the
`DEFAULT_CONTENT_NEGOTIATION_CLASS` setting). One of your own subtypes `BaseContentNegotiation` and defines
`select_renderer(n, req, renderers, format_suffix = nothing)`, returning `(renderer, media_type)`, and
`select_parser(n, req, parsers)`, a parser or `nothing` (415).

`DefaultContentNegotiation` is DRF's: a format (`?format=`, the `URL_FORMAT_OVERRIDE` setting, or a format suffix)
narrows the renderers (404 when none has it); then the Accept header's media types, the most specific first
(`application/json; indent=4`, `application/json`, `application/*`, `*/*`; quality values aren't weighed, as DRF's),
pick the first renderer that gives one of them (406 when none does). No Accept header is `*/*`.
"""
abstract type BaseContentNegotiation end
select_parser(n::BaseContentNegotiation, req, parsers) = throw(ArgumentError(".select_parser() must be implemented"))
select_renderer(n::BaseContentNegotiation, req, renderers, format_suffix = nothing) =
    throw(ArgumentError(".select_renderer() must be implemented"))
Base.@kwdef struct DefaultContentNegotiation <: BaseContentNegotiation
    max_accept_header_length::Int = 8192
    max_accept_tokens::Int = 64
    max_media_type_length::Int = 256
end
"(DRF's _MediaType) a media type's text, as given, and its parts."
struct NegotiatedType
    orig::String
    mt::Juango.MediaType
end
NegotiatedType(s::AbstractString) = NegotiatedType(String(s), Juango.MediaType(s))
"(DRF's _MediaType.precedence) 0 for `*/*`, 1 for `text/*`, 2 for `text/html` (or only a q), 3 with parameters."
mt_precedence(m::Juango.MediaType) = m.main_type == "*" ? 0 : m.sub_type == "*" ? 1 :
                                     all(p -> p.first == "q", m.params) ? 2 : 3
"(DRF's _MediaType.match) whether `other` satisfies `m`: `m`'s parameters (but q) are `other`'s, and the types match."
function mt_match(m::Juango.MediaType, other::Juango.MediaType)
    for (k, v) in m.params
        k == "q" && continue
        j = findfirst(p -> p.first == k, other.params)
        (j === nothing || other.params[j].second != v) && return false
    end
    m.sub_type != "*" && other.sub_type != "*" && other.sub_type != m.sub_type && return false
    m.main_type != "*" && other.main_type != "*" && other.main_type != m.main_type && return false
    true
end
"(DRF's media_type_matches) whether media type `lhs` (a parser's) takes `rhs` (a request's Content-Type)."
media_type_matches(lhs, rhs) = mt_match(Juango.MediaType(lhs), Juango.MediaType(rhs))
"(DRF's order_parsed_by_precedence) the media types in groups, the most specific first (each once)."
function by_precedence(types)
    groups = [NegotiatedType[] for _ in 1:4]
    for t in types
        g = groups[4-mt_precedence(t.mt)]
        any(x -> x.orig == t.orig, g) || push!(g, t)
    end
    filter(!isempty, groups)
end
"(DRF's get_accept_list) the Accept header's media types, as given (`*/*` without one), within the limits."
function get_accept_list(n::DefaultContentNegotiation, req)
    h = something(header(req, "accept", nothing), "*/*")
    if length(h) > n.max_accept_header_length
        cut = findprev(==(','), h, n.max_accept_header_length)
        h = cut === nothing ? "" : h[1:cut]
    end
    toks = String[]
    for t in split(h, ',')
        t = strip(t)
        (isempty(t) || length(t) > n.max_media_type_length) && continue
        push!(toks, String(t))
        length(toks) >= n.max_accept_tokens && break
    end
    toks
end
"(DRF's filter_renderers) the renderers of a format; 404 when there are none."
function filter_renderers(n::BaseContentNegotiation, renderers, format)
    rs = [r for r in renderers if renderer_format(r) == format]
    isempty(rs) && throw(NotFound())
    rs
end
function select_renderer(n::DefaultContentNegotiation, req, renderers, format_suffix = nothing)
    fmt = format_suffix === nothing ? get(req.GET, string(api_setting(:URL_FORMAT_OVERRIDE)), nothing) : format_suffix
    fmt === nothing || isempty(fmt) || (renderers = filter_renderers(n, renderers, fmt))
    accepts = get!(() -> NegotiatedType[NegotiatedType(t) for t in get_accept_list(n, req)], req.meta, :drf_accept_list)
    rts = [(r, Juango.MediaType(renderer_media_type(r))) for r in renderers]
    for group in by_precedence(accepts), (r, rt) in rts, a in group
        mt_match(rt, a.mt) || continue
        # (the most specific of the two: the renderer's for */*, the client's for application/json; indent=8)
        mt_precedence(rt) > mt_precedence(a.mt) || return (r, a.orig)
        return (r, join([renderer_media_type(r); ["$k=$v" for (k, v) in a.mt.params]], ";"))
    end
    throw(NotAcceptable())
end
function select_parser(n::DefaultContentNegotiation, req, parsers)
    ct = something(header(req, "content-type", nothing), "")
    length(ct) > n.max_media_type_length && return nothing
    i = findfirst(p -> media_type_matches(parser_media_type(p), ct) || parser_accepts(p, lowercase(ct)), parsers)
    i === nothing ? nothing : parsers[i]
end

media_match(pat, mt) = pat == "*/*" || pat == mt || (endswith(pat, "/*") && startswith(mt, pat[1:end-1]))
"The API's renderers, else the DEFAULT_RENDERER_CLASSES setting's."
api_renderers(api) = api.renderers === nothing ? api_setting(:DEFAULT_RENDERER_CLASSES) : api.renderers
"The API's versioning, else the DEFAULT_VERSIONING_CLASS setting's."
api_versioning(api) = api.versioning === nothing ? api_setting(:DEFAULT_VERSIONING_CLASS) : api.versioning
"The API's content negotiation, else the DEFAULT_CONTENT_NEGOTIATION_CLASS setting's."
api_negotiation(api) = api.content_negotiation === nothing ? api_setting(:DEFAULT_CONTENT_NEGOTIATION_CLASS) : as_instance(api.content_negotiation)
"The request's content negotiation (its API's, else the setting's)."
request_negotiation(req) = (n = get(req.meta, :drf_negotiation, nothing); n === nothing ? api_setting(:DEFAULT_CONTENT_NEGOTIATION_CLASS) : n)
"The renderer and the accepted media type for a request: a format suffix, else ?format=, else Accept."
function negotiate_renderer(api, req)
    fmt = get(get(req.meta, :drf_kwargs, Dict{Symbol,Any}()), :format, nothing)
    select_renderer(api_negotiation(api), req, api_renderers(api), fmt === nothing ? nothing : string(fmt))
end

"The methods a URL answers, as its Allow header lists them."
function allowed_methods(routes)
    ms = unique!(String[r.method for r in routes])
    "GET" in ms && !("HEAD" in ms) && push!(ms, "HEAD")
    "OPTIONS" in ms || push!(ms, "OPTIONS")
    ms
end

"Send an answer by the negotiated renderer (a view's own HttpResponse that isn't JSON stays as it is)."
function render_response(api, (r, accepted), req, resp, routes, path)
    length(api_renderers(api)) > 1 && patch_vary!(resp, "Accept")
    info = response_info(resp)
    ct = something(getheader(resp, "Content-Type"), "")
    info === nothing && !startswith(ct, "application/json") && return resp
    resp.status == 204 && return resp
    # (JSON as the view sent it, unless it's to be indented)
    r isa JSONRenderer && !renderer_ensure_ascii(r) && something(r.compact, api_setting(:COMPACT_JSON)) && accepted_indent(accepted) === nothing &&
        (info === nothing || info.content_type === nothing) &&
        return resp
    data = info !== nothing ? info.data : isempty(resp.body) ? nothing : JSON.parse(String(copy(resp.body)))
    ctx = Dict{Symbol,Any}(:request => req, :response => resp, :view => current_view(req), :api => api, :routes => routes, :path => path,
                           :kwargs => get(req.meta, :drf_kwargs, Dict{Symbol,Any}()),
                           :template_name => info === nothing ? nothing : info.template_name)
    out = render(r, data, accepted, ctx)
    resp.body = out isa AbstractVector{UInt8} ? out : Vector{UInt8}(codeunits(string(out)))
    cs = renderer_charset(r)
    mt = renderer_media_type(r)
    setheader!(resp, "Content-Type", info !== nothing && info.content_type !== nothing ? info.content_type :
                                     cs === nothing ? mt : mt * "; charset=" * cs)
    setheader!(resp, "Content-Length", string(length(resp.body)))
    resp
end

browsable(r) = r isa Union{BrowsableAPIRenderer,AdminRenderer}
"A browser's form standing in for PUT, PATCH and DELETE (DRF's `_method`), and for a body (`_content`, `_content_type`)."
function browser_override!(api, req)
    req.method == "POST" && any(browsable, api_renderers(api)) || return
    m = get(req.POST, "_method", nothing)
    c = get(req.POST, "_content", nothing)
    m === nothing && c === nothing && return
    m === nothing || (req.method = uppercase(m); req.meta[:drf_method_override] = true)
    c === nothing && return                                  # (an HTML form: its fields are the data)
    ct = get(req.POST, "_content_type", "application/json")
    req.body = Vector{UInt8}(codeunits(replace(c, "\r\n" => "\n")))
    req.headers["content-type"] = ct
    req.POST = QueryDict()
    nothing
end

function route_title(api, routes, path)
    meta = get(get(API_META, api, Dict{String,Any}()), path, nothing)
    meta === nothing || return (meta[1].model === nothing ?
                                titlecase(replace(something(get(VIEWSET_BASENAMES, (api, meta[1]), nothing), meta[1].basename, meta[1].label), r"[-_]" => " ")) :
                                titlecase(string(modelmeta(meta[1].model).verbose_name))) * (meta[2] === :list ? " List" : " Instance")
    path == "" && return "Api Root"
    s = first(routes).summary
    isempty(s) ? api.title : s
end

"What VIEW_NAME_FUNCTION and VIEW_DESCRIPTION_FUNCTION see: the built-in `name` and `description`, `path`, `viewset`."
function view_info(api, routes, path)
    meta = get(get(API_META, api, Dict{String,Any}()), path, nothing)
    (name = route_title(api, routes, path), description = "", path = path, viewset = meta === nothing ? nothing : meta[1],
     api = api, routes = routes)
end
"The view's name (DRF's VIEW_NAME_FUNCTION), for OPTIONS and the browsable API."
view_name(api, routes, path) = string(api_setting(:VIEW_NAME_FUNCTION)(view_info(api, routes, path)))
"The view's description (DRF's VIEW_DESCRIPTION_FUNCTION)."
view_description(api, routes, path) = string(api_setting(:VIEW_DESCRIPTION_FUNCTION)(view_info(api, routes, path)))

const STATUS_TEXT = Dict(200 => "OK", 201 => "Created", 204 => "No Content", 400 => "Bad Request", 401 => "Unauthorized",
                         403 => "Forbidden", 404 => "Not Found", 405 => "Method Not Allowed", 406 => "Not Acceptable",
                         409 => "Conflict", 415 => "Unsupported Media Type", 422 => "Unprocessable Entity", 429 => "Too Many Requests",
                         500 => "Internal Server Error", 503 => "Service Unavailable")

"""
    render_form(serializer; data = nothing) -> String

DRF's HTMLFormRenderer (and its `render_form` tag; a method of Juango's `render_form`): a serializer's writable fields as HTML inputs, one per field (a
select for choices and relations, a checkbox for a boolean, a file input for files, a textarea for text and JSON),
with `data`'s values (a dict, as the serializer's `.data` gives it).
"""
function render_form(s::BaseSerializer; data = nothing)
    io = IOBuffer()
    esc(x) = escape_html(string(x))
    vals = data isa AbstractDict ? Dict{String,Any}(string(k) => v for (k, v) in data) : Dict{String,Any}()
    for spec in form_fields(s)
        n = spec.name
        v = get(vals, n, nothing)
        print(io, "<div class=\"form-group\"><label for=\"id_", esc(n), "\">", esc(spec.label), "</label>")
        req = spec.required ? " required" : ""
        if spec.input == "checkbox"
            print(io, "<input type=\"checkbox\" id=\"id_", esc(n), "\" name=\"", esc(n), "\" value=\"true\"", v === true ? " checked" : "", ">")
        elseif spec.input == "select"
            selected = v isa AbstractVector ? Set(string.(v)) : v === nothing ? Set{String}() : Set([string(v)])
            print(io, "<select id=\"id_", esc(n), "\" name=\"", esc(n), "\"", spec.many ? " multiple" : "", req, ">")
            spec.many || spec.required || print(io, "<option value=\"\">---------</option>")
            for (cv, cl) in spec.choices
                # (DRF's cutoff option: disabled, past HTML_SELECT_CUTOFF)
                cv === SELECT_CUTOFF_VALUE && (print(io, "<option value=\"n/a\" disabled>", esc(cl), "</option>"); continue)
                print(io, "<option value=\"", esc(cv), "\"", string(cv) in selected ? " selected" : "", ">", esc(cl), "</option>")
            end
            print(io, "</select>")
        elseif spec.input == "textarea"
            t = v === nothing ? "" : v isa AbstractString ? v : JSON.json(v)
            print(io, "<textarea id=\"id_", esc(n), "\" name=\"", esc(n), "\"", req, ">", esc(t), "</textarea>")
        else
            print(io, "<input type=\"", spec.input, "\" id=\"id_", esc(n), "\" name=\"", esc(n), "\"")
            spec.input == "file" || v === nothing || print(io, " value=\"", esc(spec.input == "datetime-local" ? first(string(v), 19) : v), "\"")
            spec.max_length === nothing || print(io, " maxlength=\"", spec.max_length, "\"")
            spec.input == "number" && print(io, " step=\"any\"")
            print(io, req, ">")
        end
        spec.help === nothing || print(io, "<span class=\"help-block\">", esc(spec.help), "</span>")
        print(io, "</div>")
    end
    take_string!(io)
end
const FORM_INPUTS = Dict("boolean" => "checkbox", "choice" => "select", "multiple choice" => "select", "integer" => "number",
                         "float" => "number", "decimal" => "number", "date" => "date", "datetime" => "datetime-local", "time" => "time",
                         "email" => "email", "url" => "url", "file upload" => "file", "image upload" => "file", "json" => "textarea",
                         "list" => "textarea", "nested object" => "textarea", "dict" => "textarea")
"The value of a select's cutoff option (DRF's `Option(value = 'n/a', disabled = True)`)."
const SELECT_CUTOFF_VALUE = "n/a"
"""
    select_options(field) -> Vector{Pair{String,String}}

The options of a field's select in the browsable API's form (DRF's iter_options): a relation's rows (value => text) or
a choice field's choices, at most `html_cutoff` of them (a relation's default: the `HTML_SELECT_CUTOFF` setting; a choice
field's: none), then a disabled option saying so (`html_cutoff_text`, else `HTML_SELECT_CUTOFF_TEXT`, with `{count}`).
"""
function select_options(f)
    k, o = f.kind, f.opts
    rel = k in (:pk_related, :slug_related, :hyperlinked_related)
    cutoff = haskey(o, :html_cutoff) ? o[:html_cutoff] : rel ? api_setting(:HTML_SELECT_CUTOFF) : nothing
    text = something(get(o, :html_cutoff_text, nothing), rel ? api_setting(:HTML_SELECT_CUTOFF_TEXT) : "More than {count} items...")
    out = Pair{String,String}[]
    if rel
        qs = get(o, :queryset, nothing)
        qs isa QuerySet || return out
        rows = cutoff === nothing ? fetch(qs) : fetch(qs[1:Int(cutoff)])
        for r in rows
            v = k === :slug_related ? getproperty(r, Symbol(o[:slug_field])) : r.pk
            push!(out, string(v) => string(r))
        end
        cutoff !== nothing && length(rows) >= cutoff && push!(out, SELECT_CUTOFF_VALUE => replace(string(text), "{count}" => string(cutoff)))
    elseif haskey(o, :choice_pairs)
        cs = o[:choice_pairs]
        for (i, (v, l)) in enumerate(cs)
            cutoff !== nothing && i > cutoff && (push!(out, SELECT_CUTOFF_VALUE => replace(string(text), "{count}" => string(cutoff))); break)
            push!(out, string(v) => string(l))
        end
    end
    out
end
"A ModelSerializer relation's select: the related rows, cut off at `HTML_SELECT_CUTOFF` (DRF's)."
function relation_select_options(R, spec)
    cutoff = api_setting(:HTML_SELECT_CUTOFF)
    qs = objects(R)
    rows = cutoff === nothing ? fetch(qs) : fetch(qs[1:Int(cutoff)])
    out = Pair{String,String}[string(related_repr(spec, o)) => string(o) for o in rows]
    cutoff !== nothing && length(rows) >= cutoff &&
        push!(out, SELECT_CUTOFF_VALUE => replace(string(api_setting(:HTML_SELECT_CUTOFF_TEXT)), "{count}" => string(cutoff)))
    out
end
"The inputs of a serializer's form: name, label, input type, required, choices, many, max_length, help."
function form_fields(s::ModelSerializer)
    out = NamedTuple[]
    for n in s.fields
        writable(s, n) || continue
        haskey(s.declared, n) && (push!(out, declared_form_field(s.declared[n], n)); continue)
        m = field_metadata(s, n)
        f = findfield(modelmeta(s.model), n)
        mf = f === nothing ? m2m_field(s.model, n) : nothing
        rel = f !== nothing && f.kind in (:fk, :o2o) ? f : mf
        input, choices = get(FORM_INPUTS, m["type"], "text"), Pair{String,String}[]
        if rel !== nothing
            input = "select"
            choices = relation_select_options(related_model(rel), get(s.related, n, nothing))
        elseif haskey(m, "choices")
            choices = Pair{String,String}[string(c["value"]) => string(c["display_name"]) for c in m["choices"]]
        elseif f !== nothing && f.kind in (:text, :json)
            input = "textarea"
        end
        push!(out, (name = string(n), label = string(m["label"]), input = input, required = m["required"], choices = choices,
                    many = mf !== nothing, max_length = get(m, "max_length", nothing), help = get(m, "help_text", nothing)))
    end
    out
end
function declared_form_field(f, n::Symbol)
    m = declared_metadata(f, n)
    rel = f.kind in (:pk_related, :slug_related) && !f.read_only
    choices = rel || haskey(f.opts, :choice_pairs) ? select_options(f) : Pair{String,String}[]
    input = rel ? "select" : get(FORM_INPUTS, m["type"], f.kind === :char && get(f.opts, :style, nothing) == "textarea" ? "textarea" : "text")
    (name = string(n), label = string(m["label"]), input = input,
     required = m["required"], choices = choices, many = f.kind === :multichoice || (rel && get(f.opts, :many, false)),
     max_length = get(m, "max_length", nothing),
     help = get(m, "help_text", nothing))
end

"Whether the user may use a method on a viewset's URL (its permissions, as DRF's show_form_for_method)."
function user_may(api, vs, req, m, action)
    saved = req.method
    req.method = m
    try
        all(p -> has_permission(p, req, ViewContext(vs, action)), viewset_permissions(vs, api))
    catch e
        e isa Union{APIException,PermissionDenied} || rethrow()
        false
    finally
        req.method = saved
    end
end
"The URL of a view named `name`, or `nothing` when the project has none."
try_reverse(names...) = (for n in names; u = try reverse_url(n) catch; nothing end; u === nothing || return u; end; nothing)

"DRF's browsable API page (and AdminRenderer's): the answer, its headers, and forms for the URL's other methods."
function browsable_page(r, api, req, resp, data, routes, path)
    esc(s) = escape_html(string(s))
    title = view_name(api, routes, path)
    allow = allowed_methods(routes)
    meta = get(get(API_META, api, Dict{String,Any}()), path, nothing)
    vs, kind = meta === nothing ? (nothing, nothing) : meta
    base = api_base(req, path)
    # breadcrumbs: the API root, the list of an object's page, the page
    crumbs = Pair{String,String}[]
    path == "" || push!(crumbs, api.title => base)
    if kind === :detail
        lp = rstrip(replace(rstrip(req.path, '/'), r"/[^/]*$" => ""), '/') * (api.trailing_slash ? "/" : "")
        for (k, v) in get(API_META, api, Dict{String,Any}())
            v == (vs, :list) && (push!(crumbs, view_name(api, routes, k) => lp); break)
        end
    end
    push!(crumbs, title => req.path)
    # the viewset's extra actions for this page
    extra = Pair{String,String}[]
    if vs !== nothing
        for ea in vs.extra
            ea.detail == (kind === :detail) || continue
            push!(extra, titlecase(replace(ea.name, '_' => ' ')) => rstrip(req.path, '/') * "/" * ea.url_path * (api.trailing_slash ? "/" : ""))
        end
    end
    pg = get(req.meta, :drf_paginator, nothing)
    pager = pg !== nothing && page_controls_shown(pg) ? to_html(pg) : ""
    content = data === nothing ? "" : esc(JSON.json(to_api_json(data); pretty = 4))
    content = replace(content, r"&quot;(https?://[^&\s]+)&quot;" => s -> (u = s[7:end-6]; "&quot;<a href=\"$u\">$u</a>&quot;"))
    headers = Pair{String,String}["Allow" => join(allow, ", "), "Content-Type" => "application/json", "Vary" => "Accept"]
    for (k, v) in resp.headers
        lowercase(k) in ("content-type", "content-length", "vary", "allow") || push!(headers, k => v)
    end
    # the forms: a field-by-field one (when the serializer is known) and the raw data, for each method the user may use
    csrf = api.csrf ? "<input type=\"hidden\" name=\"csrfmiddlewaretoken\" value=\"$(esc(get_csrf_token(req)))\">" : ""
    action = esc(req.path)
    forms = Pair{String,String}[]
    for m in ("POST", "PUT", "PATCH")
        m in allow || continue
        act = m == "POST" ? :create : m == "PUT" ? :update : :partial_update
        vs === nothing || user_may(api, vs, req, m, act) || continue
        io = IOBuffer()
        s = vs === nothing || m == "PATCH" ? nothing : serializer_for(vs, req, act)
        if s isa BaseSerializer
            initial = m == "PUT" && resp.status == 200 ? data : nothing
            print(io, "<form class=\"html-form\" method=\"post\" action=\"", action, "\" enctype=\"multipart/form-data\">", csrf,
                  m == "POST" ? "" : "<input type=\"hidden\" name=\"_method\" value=\"$m\">", "<fieldset><legend>HTML form</legend>",
                  render_form(s; data = initial), "<button type=\"submit\">", m, "</button></fieldset></form>")
        end
        initial = m != "POST" && resp.status == 200 && data isa AbstractDict ? esc(JSON.json(to_api_json(data); pretty = 4)) : "{}"
        print(io, "<form class=\"raw-form\" method=\"post\" action=\"", action, "\">", csrf, "<input type=\"hidden\" name=\"_method\" value=\"", m, "\">",
              "<fieldset><legend>Raw data</legend><label>Media type: <select name=\"_content_type\"><option>application/json</option></select></label>",
              "<label>Content: <textarea name=\"_content\">", initial, "</textarea></label><button type=\"submit\">", m, "</button></fieldset></form>")
        push!(forms, m => take_string!(io))
    end
    if "DELETE" in allow && (vs === nothing || user_may(api, vs, req, "DELETE", :destroy))
        push!(forms, "DELETE" => "<form class=\"delete-form\" method=\"post\" action=\"$action\">$csrf<input type=\"hidden\" name=\"_method\" value=\"DELETE\">" *
                                 "<button type=\"submit\">DELETE</button></form>")
    end
    login, logout = try_reverse("rest_framework:login", "login"), try_reverse("rest_framework:logout", "logout")
    name = view_name(api, routes, path)
    description = view_description(api, routes, path)
    if r.template !== nothing
        return Juango.render_to_string(r.template, Dict{String,Any}(
            "content" => content, "data" => data, "name" => name, "description" => description, "request" => req, "response" => resp,
            "response_headers" => headers, "allowed_methods" => allow, "breadcrumblist" => crumbs, "extra_actions" => extra,
            "paginator" => pager, "forms" => forms, "api_title" => api.title, "login_url" => login, "logout_url" => logout); request = req)
    end
    io = IOBuffer()
    print(io, "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>", esc(title), " – ", esc(api.title), "</title>",
          "<meta name=\"robots\" content=\"NONE,NOARCHIVE\"><style>body{font-family:system-ui,sans-serif;margin:0;background:#f7f7f7;color:#222}",
          "header{background:#2c3e50;color:#fff;padding:.7em 1.2em;display:flex;justify-content:space-between}header a{color:#fff;text-decoration:none}",
          "main{max-width:70em;margin:1em auto;padding:0 1em}ul.breadcrumb{list-style:none;padding:0;display:flex;gap:.4em}ul.breadcrumb li+li:before{content:\"/ \"}",
          ".response-info{background:#fff;border:1px solid #ddd;border-radius:4px;padding:1em;overflow:auto}pre{margin:0;white-space:pre-wrap;word-break:break-word}",
          ".meta{color:#555}form{background:#fff;border:1px solid #ddd;border-radius:4px;padding:1em;margin-top:1em}textarea{width:100%;min-height:8em;font-family:monospace}",
          "fieldset{border:0;padding:0}.form-group{margin:.4em 0}.form-group label{display:block;font-weight:bold}.help-block{color:#666}",
          "button{margin-top:.5em;padding:.4em 1em}.req{font-family:monospace;margin:.6em 0}",
          "nav.pagination ul{list-style:none;display:flex;gap:.3em;padding:0}nav.pagination a{display:block;padding:.2em .6em;border:1px solid #ddd;",
          "background:#fff;text-decoration:none}nav.pagination li.active a{font-weight:bold;background:#2c3e50;color:#fff}",
          "nav.pagination li.disabled a{color:#aaa;pointer-events:none}table.admin{border-collapse:collapse;background:#fff;width:100%}",
          "table.admin td,table.admin th{border:1px solid #ddd;padding:.3em .6em;text-align:left}</style></head><body>",
          "<header><a href=\"", esc(base), "\">", esc(api.title), "</a><span class=\"auth\">")
    if is_authenticated(req.user)
        print(io, esc(Juango.get_username(req.user)))
        logout === nothing || print(io, " <a href=\"", esc(logout), "\">Log out</a>")
    elseif login !== nothing
        print(io, "<a href=\"", esc(login), "?next=", esc(urlencode_path(req.path)), "\">Log in</a>")
    end
    print(io, "</span></header><main><ul class=\"breadcrumb\">")
    for (i, (t, u)) in enumerate(crumbs)
        print(io, "<li", i == length(crumbs) ? " class=\"active\"" : "", ">", i == length(crumbs) ? esc(t) : "<a href=\"$(esc(u))\">$(esc(t))</a>", "</li>")
    end
    print(io, "</ul>")
    isempty(extra) || print(io, "<div class=\"extra-actions\"><b>Extra Actions</b><ul>",
                            join(("<li><a href=\"$(esc(u))\">$(esc(t))</a></li>" for (t, u) in extra)), "</ul></div>")
    print(io, "<h1>", esc(title), "</h1>")
    isempty(description) || print(io, "<div class=\"description\">", esc(description), "</div>")
    print(io, "<div class=\"req\"><b>", esc(req.method), "</b> ", esc(req.path), isempty(req.query_string) ? "" : "?" * esc(req.query_string), "</div>")
    isempty(pager) || print(io, "<div class=\"pagination-controls\">", pager, "</div>")
    print(io, "<div class=\"response-info\"><pre><span class=\"meta\"><b>HTTP ", resp.status, " ", get(STATUS_TEXT, resp.status, ""), "</b>\n")
    for (k, v) in headers
        print(io, "<b>", esc(k), ":</b> ", esc(v), "\n")
    end
    print(io, "</span>\n")
    r isa AdminRenderer ? print(io, "</pre>", admin_table(data, req), "<pre>") : print(io, content)
    print(io, "</pre></div>")
    for (_, f) in forms
        print(io, f)
    end
    print(io, "</main></body></html>")
    take_string!(io)
end
urlencode_path(p) = replace(p, r"[^A-Za-z0-9/._~-]" => c -> join("%" * uppercase(string(b; base = 16, pad = 2)) for b in codeunits(c)))
"AdminRenderer's table: a list's rows (or a page's results), each linking to its `url`, or an object's fields."
function admin_table(data, req)
    esc(x) = escape_html(x isa AbstractString ? x : x === nothing ? "" : JSON.json(to_api_json(x)))
    rows = data isa AbstractDict && get(data, "results", nothing) isa AbstractVector ? data["results"] : data
    io = IOBuffer()
    if rows isa AbstractVector
        cols = String[]
        for row in rows
            row isa AbstractDict && for k in keys(row)
                string(k) in cols || string(k) == "url" || push!(cols, string(k))
            end
        end
        print(io, "<table class=\"admin\"><thead><tr>", join("<th>$(escape_html(titlecase(replace(c, '_' => ' '))))</th>" for c in cols), "<th></th></tr></thead><tbody>")
        for row in rows
            row isa AbstractDict || (print(io, "<tr><td>", esc(row), "</td></tr>"); continue)
            d = Dict{String,Any}(string(k) => v for (k, v) in row)
            print(io, "<tr>", join("<td>$(esc(get(d, c, nothing)))</td>" for c in cols))
            u = get(d, "url", nothing)
            print(io, "<td>", u isa AbstractString ? "<a href=\"$(escape_html(u))\">View</a>" : "", "</td></tr>")
        end
        print(io, "</tbody></table>")
    elseif data isa AbstractDict
        print(io, "<table class=\"admin\"><tbody>")
        for (k, v) in data
            print(io, "<tr><th>", escape_html(titlecase(replace(string(k), '_' => ' '))), "</th><td>", esc(v), "</td></tr>")
        end
        print(io, "</tbody></table>")
    else
        print(io, "<pre>", esc(data), "</pre>")
    end
    take_string!(io)
end
"The API's root URL from a request to one of its paths."
api_base(req, path) = (p = replace(path, r"\{\w+\}" => "x"); n = count(==('/'), strip(p, '/')) + (isempty(strip(p, '/')) ? 0 : 1);
                       parts = split(rstrip(req.path, '/'), '/'); join(parts[1:max(1, length(parts) - n)], '/') * "/")

# --- OPTIONS (DRF's SimpleMetadata) --------------------------------------------------------------------------

"The viewset behind each of an API's paths, for OPTIONS and the browsable API's titles."
const API_META = IdDict{Any,Dict{String,Any}}()

const DRF_FIELD_TYPES = Dict(:bool => "boolean", :date => "date", :datetime => "datetime", :time => "time", :decimal => "decimal",
                             :float => "float", :uuid => "uuid", :email => "email", :url => "url", :slug => "slug",
                             :duration => "duration", :json => "json", :file => "file upload", :image => "image upload")
function field_metadata(s::ModelSerializer, n::Symbol)
    haskey(s.declared, n) && return declared_metadata(s.declared[n], n)
    f = findfield(modelmeta(s.model), n)
    ro = !writable(s, n) || (f !== nothing && !f.editable) || n in (:id, :pk)
    d = Dict{String,Any}("read_only" => ro)
    if f === nothing
        d["type"] = n in (:id, :pk) ? "integer" : "field"
        d["required"] = false
        d["label"] = n in (:id, :pk) ? "ID" : uppercasefirst(replace(string(n), '_' => ' '))
        return d
    end
    d["type"] = f.choices !== nothing ? "choice" : f.kind in (:fk, :o2o, :m2m) ? "field" : f.kind in INT_KINDS ? "integer" :
                f.kind in STRING_KINDS ? get(DRF_FIELD_TYPES, f.kind, "string") : get(DRF_FIELD_TYPES, f.kind, "field")
    bf = get(s.built, n, nothing)
    d["required"] = !ro && (bf === nothing ? ser_required(f) : bf.required)
    vn = string(f.verbose_name)
    d["label"] = bf !== nothing && bf.label !== nothing && !isempty(bf.label) ? bf.label :
                 uppercasefirst(isempty(vn) ? replace(string(n), '_' => ' ') : vn)
    bf !== nothing && bf.help_text !== nothing ? (d["help_text"] = bf.help_text) :
        isempty(string(f.help_text)) || (d["help_text"] = string(f.help_text))
    f.max_length === nothing || f.kind in (:fk, :o2o) || (d["max_length"] = f.max_length)
    if f.kind === :decimal
        f.max_digits === nothing || (d["max_digits"] = f.max_digits)
        f.decimal_places === nothing || (d["decimal_places"] = f.decimal_places)
    end
    for v in f.validators
        v isa Juango.MinValueValidator && (d["min_value"] = to_api_json(v.limit))
        v isa Juango.MaxValueValidator && (d["max_value"] = to_api_json(v.limit))
    end
    if f.choices isa AbstractVector
        d["choices"] = Any[Dict("value" => c.first, "display_name" => string(c.second)) for c in f.choices if c isa Pair && !(c.second isa AbstractVector)]
    end
    d
end
"OPTIONS metadata for a declared field (DRF's SimpleMetadata.get_field_info); `n` nothing: a list's child, without a label."
function declared_metadata(f, n::Union{Nothing,Symbol})
    t = Dict(:bool => "boolean", :char => "string", :email => "email", :regex => "regex", :slug => "slug", :url => "url", :uuid => "string",
             :ip => "string", :int => "integer", :bigint => "integer", :float => "float", :decimal => "decimal", :datetime => "datetime",
             :date => "date", :time => "time", :duration => "duration", :choice => "choice", :multichoice => "multiple choice",
             :filepath => "choice", :file => "file upload", :image => "image upload", :list => "list", :dict => "nested object",
             :hstore => "nested object", :json => "json", :nested => get(f.opts, :many, false) ? "field" : "nested object")
    d = Dict{String,Any}("type" => get(t, f.kind, "field"), "required" => f.required, "read_only" => f.read_only)
    (f.label !== nothing || n !== nothing) && (d["label"] = something(f.label, n === nothing ? "" : uppercasefirst(replace(string(n), '_' => ' '))))
    f.help_text === nothing || (d["help_text"] = f.help_text)
    for k in (:max_length, :min_length, :max_value, :min_value, :max_digits, :decimal_places)
        v = get(f.opts, k, nothing)
        v === nothing || (d[string(k)] = to_api_json(v))
    end
    haskey(f.opts, :choice_pairs) && !f.read_only &&
        (d["choices"] = Any[Dict("value" => to_api_json(c.first), "display_name" => string(c.second)) for c in f.opts[:choice_pairs]])
    # (a list's child, a nested serializer's fields: DRF's child and children)
    c = get(f.opts, :child, nothing)
    c isa SerializerField && (d["child"] = declared_metadata(c, nothing))
    if f.kind === :nested && f.opts[:serializer] isa BaseSerializer
        inner = get_serializer_info(SimpleMetadata(), f.opts[:serializer])
        get(f.opts, :many, false) ? (d["child"] = Dict{String,Any}("type" => "nested object", "required" => f.required,
                                                                    "read_only" => f.read_only, "children" => inner)) : (d["children"] = inner)
    end
    d
end
serializer_metadata(s::ModelSerializer) =
    Dict{String,Any}(string(n) => field_metadata(s, n) for n in vcat(s.fields, Symbol[c.first for c in s.computed]) )

"""
    BaseMetadata / SimpleMetadata()

How OPTIONS is answered (DRF's metadata classes): `API(...; metadata = SimpleMetadata())`, else the
`DEFAULT_METADATA_CLASS` setting; `metadata = false` (or the setting `nothing`) answers OPTIONS with 405, as DRF's
`metadata_class = None`. One of your own subtypes `BaseMetadata` and defines `determine_metadata(m, req, view)`,
returning the answer's data; `view` has `name`, `description`, `path`, `viewset`, `kind` (`:list`, `:detail` or
`nothing`), `api`, `routes` and `kwargs`.

`SimpleMetadata` gives DRF's: `name`, `description`, `renders`, `parses`, and for a viewset's URL `actions`, the fields
of what `POST` (a list) or `PUT` (an object) take, when the user may do it (`get_serializer_info(m, serializer)`, each
field's `get_field_info(m, field)`: `type`, `required`, `read_only`, `label`, `help_text`, `min_length`/`max_length`,
`min_value`/`max_value`, `max_digits`/`decimal_places`, `choices`, a list's `child` and a nested serializer's `children`).
"""
abstract type BaseMetadata end
determine_metadata(m::BaseMetadata, req, view) = throw(ArgumentError("determine_metadata(self, request, view) must be implemented"))
struct SimpleMetadata <: BaseMetadata end
function determine_metadata(m::SimpleMetadata, req, view)
    d = Dict{String,Any}("name" => view.name, "description" => view.description,
                         "renders" => String[renderer_media_type(r) for r in api_renderers(view.api)],
                         "parses" => String[parser_media_type(p) for p in request_parsers(req)])
    a = determine_actions(m, req, view)
    isempty(a) || (d["actions"] = a)
    d
end
"(DRF's determine_actions) the fields PUT and POST take, for the methods the user may use (and the object, for PUT)."
function determine_actions(m::BaseMetadata, req, view)
    actions = Dict{String,Any}()
    vs = view.viewset
    vs === nothing && return actions
    allow = allowed_methods(view.routes)
    for method in ("PUT", "POST")
        method in allow || continue
        act = method == "POST" ? :create : :update
        user_may(view.api, vs, req, method, act) || continue
        if method == "PUT" && view.kind === :detail && (vs.model !== nothing || vs.queryset !== nothing || vs.get_object !== nothing)
            saved = req.method
            req.method = "PUT"
            ok = try
                perms = viewset_permissions(vs, view.api)
                get_object(ViewContext(vs, act, req, view.kwargs, view.api, collect(Any, perms), collect(Any, viewset_schemes(vs, view.api))))
                true
            catch e
                e isa Union{APIException,PermissionDenied,Http404} || rethrow()
                false
            finally
                req.method = saved
            end
            ok || continue
        end
        s = serializer_for(vs, req, act)
        s isa BaseSerializer && (actions[method] = get_serializer_info(m, s))
    end
    actions
end
"`get_serializer_info(metadata, serializer)`: each field's `get_field_info` (hidden fields left out)."
get_serializer_info(m::BaseMetadata, s::ModelSerializer) =
    Dict{String,Any}(string(n) => (haskey(s.declared, n) ? get_field_info(m, s.declared[n], n) : field_metadata(s, n))
                     for n in vcat(s.fields, Symbol[c.first for c in s.computed]) if !(haskey(s.declared, n) && s.declared[n].kind === :hidden))

"The API's metadata class, else DEFAULT_METADATA_CLASS's (`false`/`nothing`: OPTIONS isn't answered)."
api_metadata(api) = api.metadata === nothing ? api_setting(:DEFAULT_METADATA_CLASS) : api.metadata === false ? nothing : as_instance(api.metadata)
function options_response(api, routes, req, path)
    allow = allowed_methods(routes)
    m = api_metadata(api)
    m === nothing && throw(MethodNotAllowed("OPTIONS"; headers = ["Allow" => join(filter(!=("OPTIONS"), allow), ", ")]))
    meta = get(get(API_META, api, Dict{String,Any}()), path, nothing)
    vs, kind = meta === nothing ? (nothing, nothing) : meta
    i = findfirst(rt -> rt.auth isa ViewSetAuth, routes)
    i === nothing || viewset_authenticate(req, route_schemes(api, routes[i]))
    view = (name = view_name(api, routes, path), description = view_description(api, routes, path), path = path, viewset = vs,
            kind = kind, api = api, routes = routes, kwargs = get(req.meta, :drf_kwargs, Dict{Symbol,Any}()))
    r = drf_json(to_api_json(determine_metadata(m, req, view)))
    setheader!(r, "Allow", join(allow, ", "))
    r
end

"""
DRF's SessionAuthentication: an unsafe request that the session cookie authenticates (not the API's own
`auth`, which a request presents in its Authorization header) must pass the CSRF check, although the API's
routes are CSRF-exempt. `nothing` when it passes or doesn't apply, else the 403.
"""
function session_csrf_failure(api, routes, req)
    api.csrf && (req.meta[:drf_csrf_ok] = true; return nothing)          # (the middleware checked it)
    req.method in DRF_SAFE_METHODS && return nothing
    (haskey(req.meta, :force_auth) || get(req.meta, :dont_enforce_csrf, false)) && return nothing   # (the test client's)
    is_authenticated(req.user) || return nothing
    # (only where the session would be the one to authenticate it: a route's SessionAuthentication, before any
    # scheme the request brings credentials for. SessionAuthentication checks again when this hasn't.)
    any(rt -> session_authenticates(route_schemes(api, rt), req), routes) || return nothing
    try
        check_csrf(req)
        req.meta[:drf_csrf_ok] = true
        nothing
    catch e
        e isa CsrfFailure || rethrow()
        drf_detail("CSRF Failed: $(e.reason)", 403)
    end
end
function session_authenticates(schemes, req)
    for s in schemes
        s isa SessionAuthentication && return true
        claims_request(s, req) && return false
    end
    false
end

"Serve one of an API's URLs: browser forms, the renderer, the version, then the route (or OPTIONS)."
function api_dispatch(api, routes, req, pathvals, path)
    renderer = (JSONRenderer(), "application/json")
    req.meta[:drf_kwargs] = pathvals
    api.parsers === nothing || (req.meta[:drf_parsers] = api.parsers)
    req.meta[:drf_negotiation] = api_negotiation(api)
    resp = guarded(req, api.exception_handler) do
        # (before a browser form's _method / _content turns its POST into a PUT, PATCH or DELETE)
        r = session_csrf_failure(api, routes, req)
        r === nothing || return r
        browser_override!(api, req)
        renderer = negotiate_renderer(api, req)
        req.meta[:api_versioning] = api_versioning(api)
        req.meta[:api_version] = determine_version(req.meta[:api_versioning], req, pathvals)
        if req.method == "OPTIONS" && !any(r -> r.method == "OPTIONS", routes)
            return options_response(api, routes, req, path)
        end
        i = findfirst(r -> r.method == req.method || (req.method == "HEAD" && r.method == "GET"), routes)
        i === nothing && throw(MethodNotAllowed(req.method; headers = ["Allow" => join(allowed_methods(routes), ", ")]))
        rt = routes[i]
        isempty(rt.decorators) && return run_route(api, rt, req, pathvals)
        # (view decorators around the route, as Django's on a view: cache_page, vary_on_headers ...; outermost first)
        view = (r; kw...) -> run_route(api, rt, r, pathvals)
        for d in reverse(rt.decorators)
            view = d(view)
        end
        Juango.to_response(view(req))
    end
    render_response(api, renderer, req, resp, routes, path)
end
