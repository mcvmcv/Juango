# Serializers and fixtures ----------------------------------------------------------------------------
#
#     s = serialize(:json, objects(Post); indent = 2)       # Django's format:
#     # [{"model": "blog.post", "pk": 1, "fields": {"title": "...", "author": 3, "tags": [1, 2]}}]
#     for d in deserialize(:json, s); save!(d); end
#
#     dumpdata("blog"; output = "blog.json")                # manage.jl dumpdata blog --indent 2
#     loaddata("blog.json")                                 # manage.jl loaddata initial_data
#
# Formats: `:json` (a list), `:jsonl` (one object per line), `:yaml` and `:xml` (fixtureformats.jl). Foreign keys and many-to-many
# values are primary keys, or natural keys when asked (`natural_foreign = true`) for models
# that define them:
#
#     Juango.natural_key(a::Author) = (a.email,)
#     Juango.get_by_natural_key(::Type{Author}, email) = get(Author; email = email)

"""
A fixture or serialized data that can't be read (Django's `DeserializationError`): an unknown model,
a value a field can't take (the message names the object and the value), or text that isn't the format.
"""
struct DeserializationError <: Exception
    msg::String
end
Base.showerror(io::IO, e::DeserializationError) = print(io, "DeserializationError: ", e.msg)

"A model's natural key (a tuple identifying an object without its id); define a method for your models."
natural_key(obj) = nothing
"The object with this natural key; define a method alongside `natural_key`."
get_by_natural_key(@nospecialize(T::Type), args...) = throw(ArgumentError("$(nameof(T)) has no get_by_natural_key method"))
Base.@nospecializeinfer has_natural_key(@nospecialize(T::Type)) = hasmethod(natural_key, Tuple{T}) && which(natural_key, Tuple{T}).sig != Tuple{typeof(natural_key),Any}

Base.@nospecializeinfer serial_label(@nospecialize(T::Type)) = lowercase(model_label(T))

"""
A datetime as Django's JSON encoder writes it: ISO 8601, milliseconds only when there are some, an aware one with its
own offset (`+07:00`, `Z` for UTC).
"""
function serial_datetime(v)
    local_ = v isa TimeZones.ZonedDateTime ? DateTime(v) : v
    s = Dates.format(local_, millisecond(local_) == 0 ? "yyyy-mm-ddTHH:MM:SS" : "yyyy-mm-ddTHH:MM:SS.sss")
    v isa TimeZones.ZonedDateTime || return s
    off = Dates.value(DateTime(v) - DateTime(TimeZones.astimezone(v, UTC_TZ))) ÷ 60_000      # minutes
    off == 0 && return s * "Z"
    s * (off < 0 ? "-" : "+") * lpad(abs(off) ÷ 60, 2, '0') * ":" * lpad(abs(off) % 60, 2, '0')
end
function serial_value(f::Field, v)
    v === nothing && return nothing
    v isa Model && return v.id
    v isa DateTime && return serial_datetime(v)
    v isa TimeZones.ZonedDateTime && return serial_datetime(v)
    v isa Date && return string(v)
    v isa UUID && return string(v)
    v isa Dates.Time && return time_string(v)
    f.kind === :binary && return base64encode(v)                      # as Django
    v isa Duration && return duration_string(v; serial = true)   # Django's "1 02:00:00"
    v isa Decimal && return string(v)                  # as Django: "19.90", exactly
    v isa FieldFile && return v.name
    if extension_kind(f.kind)
        kv = kind_serial_value(Val(f.kind), f, v)
        kv === NOTFOUND || return kv
    end
    v isa ValueRange && return Dict("lower" => serial_value(f, v.lower), "upper" => serial_value(f, v.upper), "bounds" => v.bounds)
    v isa Symbol && return string(v)
    v
end

"A field's value as serialized: a custom field's `value_to_string(obj)` for a value that isn't nothing (#494), else `serial_value`."
Base.@nospecializeinfer function custom_serial_value(@nospecialize(obj::Model), f::Field, v)
    h = field_hook(f, :value_to_string)
    h === nothing || v === nothing ? serial_value(f, v) : h(obj)
end
"""
A foreign key's value as serialized: as the field it points at writes its values; a value that isn't a JSON one (a
custom key field's own type) as its text, as Django's `str(value)` of a value that isn't a protected type (#581).
"""
function fk_serial_value(f::Field, id)
    id === nothing && return nothing
    tn = fk_to_field(f)
    v = tn === nothing ? serial_value(f, id) : serial_value(getfield_meta(related_model(f), tn), id)
    v isa Union{Nothing,Bool,Number,AbstractString,AbstractVector,AbstractDict} ? v : string(v)
end
"A foreign key's value read back: through the to_python of the field it points at, as Django's ForeignKey.to_python (#581)."
function fk_deserial_value(f::Field, v)
    tn = fk_to_field(f)
    tn === nothing && return v
    h = field_hook(getfield_meta(related_model(f), tn), :to_python)
    h === nothing || v === nothing ? v : h(v)
end
"One object as Django's serialized dict."
Base.@nospecializeinfer function serialize_object(@nospecialize(obj::Model); fields = nothing, natural_foreign = false, natural_primary = false)
    T = typeof(obj)
    d = JSON.Object{String,Any}("model" => serial_label(T))     # (ordered: model, pk, fields in the model's order, as Django)
    if !natural_primary || natural_key(obj) === nothing
        pk = obj.pk
        # (a composite key: its parts, each as its field writes it: a UUID or datetime as text)
        d["pk"] = multi_pk(T) ? (pk === nothing ? nothing : Any[serial_value(f, field_data(obj, attname(f))) for f in pk_fields(T)]) :
                  pk isa Tuple ? collect(pk) : pk isa UUID ? string(pk) :
                  natural_pk(T) ? custom_serial_value(obj, pk_fields(T)[1], pk) : pk
    end
    fs = JSON.Object{String,Any}()
    for f in all_fields(T)
        (fields === nothing || f.name in fields) || continue
        f.generated === nothing || continue
        if f.kind === :fk
            id = value_from_object(f, obj)
            R = related_model(f)
            fs[string(f.name)] = id !== nothing && natural_foreign && has_natural_key(R) ?
                collect(natural_key(get(base_objects(R); id = id))) : fk_serial_value(f, id)
        else
            fs[string(f.name)] = custom_serial_value(obj, f, value_from_object(f, obj))
        end
    end
    for f in modelmeta(concrete_model(T)).m2m
        (fields === nothing || f.name in fields) || continue
        through_model(f) <: AutoThrough || continue      # (a through model of its own is serialized as its rows, as Django)
        R = related_model(f)
        rel = collect(getproperty(obj, f.name))
        fs[string(f.name)] = natural_foreign && has_natural_key(R) ? [collect(natural_key(r)) for r in rel] : [r.id for r in rel]
    end
    d["fields"] = fs
    d
end

"""
    serialize(format, objects; fields = nothing, natural_foreign = false, natural_primary = false, indent = nothing) -> String

Serialize model instances (a queryset or any collection) as `:json`, `:jsonl`, `:yaml` or
`:xml` (Django's formats). `indent` applies to JSON and XML. `:python` gives the objects' dictionaries (Django's
internal "python" format). A format of SERIALIZATION_MODULES or `register_serializer` is written by its `serialize`.
"""
function serialize(format::Symbol, objs; fields = nothing, natural_foreign = false, natural_primary = false, indent = nothing, kw...)
    objs = collect(objs)
    format in UNREGISTERED_SERIALIZERS && throw(SerializerDoesNotExist(string(format)))
    m = serializer_module(format)
    if m !== nothing                               # (SERIALIZATION_MODULES, register_serializer)
        f = serializer_module_function(m, :serialize)
        f === nothing && throw(ArgumentError("the serializer module of :$format has no serialize function"))
        return f(objs; fields, natural_foreign, natural_primary, indent, kw...)
    end
    # (a package's format: JuangoGIS's :geojson, with its own keywords)
    format in SERIAL_FORMATS || format === :python || return serialize_format(Val(format), objs; fields, indent, kw...)
    ds = AbstractDict{String,Any}[serialize_object(o; fields = fields === nothing ? nothing : Symbol.(fields),
                                           natural_foreign = natural_foreign, natural_primary = natural_primary) for o in objs]
    format === :python ? ds :
    format === :json ? (indent === nothing ? JSON.json(ds) : JSON.json(ds; pretty = indent)) :
    format === :jsonl ? join(JSON.json(d) * "\n" for d in ds) :
    format === :yaml ? yaml_dump(ds, objs) : xml_dump(ds, objs; indent = indent)
end
const SERIAL_FORMATS = (:json, :jsonl, :yaml, :xml)

# Serializer modules (Django's SERIALIZATION_MODULES and register_serializer) ------------------------------------

"A serialization format that isn't registered (Django's `SerializerDoesNotExist`)."
struct SerializerDoesNotExist <: Exception
    format::String
end
Base.showerror(io::IO, e::SerializerDoesNotExist) = print(io, "SerializerDoesNotExist: ", e.format)

const REGISTERED_SERIALIZERS = Dict{Symbol,Any}()
const UNREGISTERED_SERIALIZERS = Set{Symbol}()

"""
The serializer module of a format of SERIALIZATION_MODULES or `register_serializer` (they override the built-in
formats), or `nothing`. A module is a Julia `Module`, a NamedTuple or a Dict with a `serialize(objects; fields,
natural_foreign, natural_primary, indent, kw...) -> String` and/or a `deserialize(data; kw...)` (giving the objects'
dictionaries, as Django's "python" format has them, or `DeserializedObject`s) and optionally `internal_use_only = true`;
or a dotted name (`"MyApp.CsvSerializer"`) of one.
"""
function serializer_module(format::Symbol)
    format in UNREGISTERED_SERIALIZERS && return nothing
    m = get(REGISTERED_SERIALIZERS, format, nothing)
    if m === nothing
        mods = get(settings, :SERIALIZATION_MODULES, nothing)
        mods === nothing && return nothing
        m = get(mods, string(format), get(mods, format, nothing))
        m === nothing && return nothing
    end
    if m isa AbstractString
        v = resolve_dotted(m)
        v === nothing && throw(ArgumentError("cannot load the serializer module $(repr(m)) of :$format (SERIALIZATION_MODULES)"))
        m = v
    end
    m
end
serializer_module_function(m::Module, name::Symbol) = isdefined(m, name) ? getfield(m, name) : nothing
serializer_module_function(m::NamedTuple, name::Symbol) = get(m, name, nothing)
serializer_module_function(m::AbstractDict, name::Symbol) = get(m, string(name), get(m, name, nothing))
serializer_module_function(m, name::Symbol) = nothing

"""
    register_serializer(format, serializer_module)

Adds (or replaces) a serialization format, as Django's: `serializer_module` as in SERIALIZATION_MODULES (a Module,
NamedTuple or Dict with `serialize` and/or `deserialize`).
"""
function register_serializer(format, m)
    REGISTERED_SERIALIZERS[Symbol(format)] = m
    delete!(UNREGISTERED_SERIALIZERS, Symbol(format))
    nothing
end
"""
    unregister_serializer(format)

Removes a serialization format, a built-in one too (Django's); an unknown one is a `SerializerDoesNotExist`.
"""
function unregister_serializer(format)
    f = Symbol(format)
    f in serializer_formats() || throw(SerializerDoesNotExist(string(format)))
    delete!(REGISTERED_SERIALIZERS, f)
    push!(UNREGISTERED_SERIALIZERS, f)
    nothing
end
"""
    get_serializer(format) -> function (objects; kw...)

The function `serialize(format, ...)` calls for a format (Django's `get_serializer`), or a `SerializerDoesNotExist`.
"""
function get_serializer(format)
    f = Symbol(format)
    f in serializer_formats() || throw(SerializerDoesNotExist(string(format)))
    (objs; kw...) -> serialize(f, objs; kw...)
end
"""
    get_deserializer(format) -> function (data; kw...)

The function `deserialize(format, ...)` calls for a format (Django's `get_deserializer`), or a `SerializerDoesNotExist`.
"""
function get_deserializer(format)
    f = Symbol(format)
    f in serializer_formats() || throw(SerializerDoesNotExist(string(format)))
    (data; kw...) -> deserialize(f, data; kw...)
end
"The formats for users (Django's `get_public_serializer_formats`): all but the internal ones (`:python`)."
get_public_serializer_formats() =
    [f for f in serializer_formats() if f !== :python &&
     (m = serializer_module(f); m === nothing || serializer_module_function(m, :internal_use_only) !== true)]
"The formats a fixture file name can end with: the built-in ones' extensions and each serializer module's name."
fixture_extensions() = unique!(vcat([".json", ".jsonl", ".yaml", ".yml", ".xml"],
                                    [".$f" for f in serializer_formats() if serializer_module(f) !== nothing]))

"The compressions a fixture file can have, as Django's: .gz and .zip read by Juango, .bz2, .lzma and .xz through the bzip2 and xz programs."
const FIXTURE_COMPRESSIONS = (".gz", ".zip", ".bz2", ".lzma", ".xz")
const COMPRESSION_TOOLS = Dict(".bz2" => ("bzip2", String[]), ".xz" => ("xz", String[]), ".lzma" => ("xz", ["--format=lzma"]))
function compression_cmd(z, args)
    prog, extra = COMPRESSION_TOOLS[z]
    exe = Sys.which(prog)
    exe === nothing && throw(ArgumentError("$z fixtures need the $prog program on the PATH (Juango runs it to read and write them)"))
    `$exe $extra $args`
end
"`bytes` compressed for a file name's suffix (.gz, .zip, .bz2, .lzma, .xz), as Django's dumpdata --output; other names as they are."
function compress_for(path::AbstractString, bytes::Vector{UInt8})
    z = strip_compression(path)[2]
    z === nothing && return bytes
    z == ".gz" && return transcode(CodecZlib.GzipCompressor, bytes)
    z == ".zip" && return zip_bytes([(basename(strip_compression(path)[1]), bytes)]; deflate = true)
    read(pipeline(compression_cmd(z, ["-c"]); stdin = IOBuffer(bytes)))
end
"A fixture name without its compression suffix, and the suffix (`nothing` without one)."
function strip_compression(name::AbstractString)
    for z in FIXTURE_COMPRESSIONS
        endswith(name, z) && return String(name[1:end-length(z)]), z
    end
    String(name), nothing
end

"The serialization format of a fixture file, from its extension."
fixture_format(path::AbstractString) = (p = strip_compression(path)[1]; ext = lstrip(splitext(p)[2], '.');
                                        !isempty(ext) && serializer_module(Symbol(ext)) !== nothing ? Symbol(ext) : endswith(p, ".jsonl") ? :jsonl : endswith(p, ".yaml") || endswith(p, ".yml") ? :yaml :
                                        endswith(p, ".xml") ? :xml : :json)

"A fixture file's text (a `.gz`, `.bz2`, `.lzma` or `.xz` one decompressed, a `.zip` one's single file, as Django's compressed fixtures)."
function fixture_text(path::AbstractString)
    endswith(path, ".gz") && return String(transcode(CodecZlib.GzipDecompressor, read(path)))
    for z in (".bz2", ".lzma", ".xz")
        endswith(path, z) && return String(read(compression_cmd(z, ["-dc", path])))
    end
    if endswith(path, ".zip")
        entries = [v for (k, v) in unzip_entries(read(path)) if !endswith(k, "/")]
        length(entries) == 1 || throw(ArgumentError("Zip-compressed fixtures must contain one file."))
        return String(entries[1])
    end
    read(path, String)
end

"An object read by `deserialize`: `save!` it to write it with its many-to-many values."
struct DeserializedObject
    object::Model
    m2m::Dict{Symbol,Vector{Any}}
    given::Union{Nothing,Set{Symbol}}    # the fields the fixture gave (attnames), or nothing for all of them
end
DeserializedObject(obj::Model, m2m::Dict{Symbol,Vector{Any}}) = DeserializedObject(obj, m2m, nothing)
Base.show(io::IO, d::DeserializedObject) = print(io, "<DeserializedObject: ", typeof(d.object), " ", repr(d.object.pk), ">")

resolve_ref(R::Type, v) = v isa AbstractVector && has_natural_key(R) ? get_by_natural_key(R, v...).id : v

"One field's value from its serialized (JSON) form: the inverse of `serial_value`."
function deserial_value(f::Field, v)
    h = field_hook(f, :to_python)
    h === nothing || return h(v)               # a custom field's to_python, as Django's deserializers (#494)
    v === nothing && return nothing
    f.kind === :fk && return pk_value(related_model(f), v)
    # (Django's fixtures give a range as JSON text, bounds as text: "{\"lower\": \"0\", ...}", "{\"empty\": true}")
    f.kind in RANGE_KINDS && v isa AbstractString && startswith(lstrip(v), "{") && (v = JSON.parse(v))
    if f.kind in RANGE_KINDS && v isa AbstractDict
        get(v, "empty", false) === true && return ValueRange(; empty = true)
        conv(x) = x === nothing ? nothing : f.kind === :intrange ? (x isa AbstractString ? parse(Int, x) : Int(x)) : f.kind === :daterange ? Date(x) :
                  f.kind === :decimalrange ? to_decimal(x) :
                  something(parse_aware_datetime(x), todatetime(x))
        return ValueRange(conv(get(v, "lower", nothing)), conv(get(v, "upper", nothing)); bounds = get(v, "bounds", "[)"))
    end
    f.kind === :binary && v isa AbstractString && return base64decode(v)
    f.kind === :array && v isa AbstractVector && return collect(v)
    # an aware datetime stays aware, as Django's to_python (from_db would make it naive without USE_TZ)
    f.kind === :datetime && v isa AbstractString && (z = parse_aware_datetime(v)) !== nothing && return z
    from_db(f, v)
end

function deserialize_one(d::AbstractDict; ignorenonexistent::Union{Nothing,Bool} = nothing)
    label = string(get(d, "model", ""))
    T = try
        get_model(label)
    catch e
        e isa ImproperlyConfigured || rethrow()
        ignorenonexistent === true && return nothing          # (a model that's gone: skipped, Django's #21799)
        throw(DeserializationError("Invalid model identifier: '$label'"))
    end
    fs = get(d, "fields", Dict{String,Any}())
    if ignorenonexistent !== true                             # a field the model doesn't have is an error, as Django's
        known = Set(vcat([string(f.name) for f in all_fields(T)], [string(attname(f)) for f in all_fields(T)],
                         [string(f.name) for f in modelmeta(concrete_model(T)).m2m],
                         natural_pk(T) ? String[] : ["id"]))                   # (the implicit id is a field too, as Django's)
        for k in keys(fs)
            string(k) in known || throw(DeserializationError("$(nameof(T)) has no field named '$k' (a fixture written before " *
                                                             "the field was renamed or removed? ignorenonexistent = true skips it)"))
        end
    end
    data = Dict{Symbol,Any}()
    m2m = Dict{Symbol,Vector{Any}}()
    for f in all_fields(T)
        f.generated === nothing || continue
        # (a key's field also by its attname, `"tenant_id": 1`, as Django reads it)
        fk_ = haskey(fs, string(f.name)) ? string(f.name) : haskey(fs, string(attname(f))) ? string(attname(f)) : nothing
        fk_ === nothing && continue
        v = fs[fk_]
        data[attname(f)] = try
            if f.kind === :fk && v !== nothing
                fk_deserial_value(f, pk_value(related_model(f), check_key_value(related_model(f), f, resolve_ref(related_model(f), v))))
            else
                x = deserial_value(f, v)
                # a date or time that didn't parse stays text: refused here, not by the database later
                f.kind in (:date, :datetime, :time) && x isa AbstractString &&
                    throw(ArgumentError("'$x' value has an invalid format for a $(f.kind) field"))
                x
            end
        catch e
            e isa DeserializationError && rethrow()
            # as Django's: "<the error>: (app.model:pk=1) field_value was 'x'"
            throw(DeserializationError("$(sprint(showerror, e)): ($(serial_label(T)):pk=$(something(get(d, "pk", nothing), "None"))) field_value was '$v'"))
        end
    end
    for f in modelmeta(concrete_model(T)).m2m
        haskey(fs, string(f.name)) || continue
        through_model(f) <: AutoThrough || continue      # (its rows come as objects of the through model)
        # (natural keys are looked up when the object is saved: the objects they name may be saved just before, as
        # with Django's lazy deserializer)
        m2m[f.name] = collect(Any, fs[string(f.name)])
    end
    # a composite key's parts from "pk" (as Django's): the fields not given, from it
    pkv = get(d, "pk", nothing)
    if multi_pk(T) && pkv !== nothing
        fs_ = pk_fields(T)
        pkv isa AbstractVector && length(pkv) == length(fs_) ||
            throw(DeserializationError("($(serial_label(T)):pk=$(JSON.json(pkv))) a composite primary key needs $(length(fs_)) values"))
        for (f, x) in zip(fs_, pkv)
            haskey(data, attname(f)) && continue
            data[attname(f)] = try
                f.kind === :fk ? (x isa AbstractString ? parse_pk(related_model(f), x) : x) :
                    (x isa AbstractString && f.kind in INT_KINDS ? parse(Int, x) : deserial_value(f, x))
            catch e
                e isa DeserializationError && rethrow()
                throw(DeserializationError("$(sprint(showerror, e)): ($(serial_label(T)):pk=$(JSON.json(pkv))) field_value was '$x'"))
            end
        end
    end
    obj = T()
    od = (getfield(obj, :_data)::Dict{Symbol,Any})
    for (k, v) in data
        od[k] = v
    end
    pk = get(d, "pk", nothing)
    if pk === nothing && has_natural_key(T)          # natural primary key: find the existing row, if any
        existing = try get_by_natural_key(T, natural_key(obj)...) catch; nothing end
        existing === nothing || (pk = existing.id)
    end
    is_composite(T) || (od[:id] = pk === nothing ? nothing : pk_value(T, pk))
    DeserializedObject(obj, m2m, Set{Symbol}(keys(data)))
end

"""
    deserialize(format, data) -> Vector{DeserializedObject}

Read objects written by `serialize` (or Django's `dumpdata`). Nothing is saved until you
call `save!` on each.
"""
function deserialize(format::Symbol, data; ignorenonexistent::Union{Nothing,Bool} = nothing)
    out = DeserializedObject[]
    for d in serial_items(format, data; ignorenonexistent)
        d isa DeserializedObject && (push!(out, d); continue)       # (a serializer module's own objects)
        o = deserialize_one(d; ignorenonexistent)
        o === nothing || push!(out, o)
    end
    out
end
# The objects' dicts of a fixture (deserialize_one makes each an object: loaddata saves each before reading the next,
# so a natural key may name an object earlier in the file, as Django's lazy deserializer)
function serial_items(format::Symbol, data; ignorenonexistent::Union{Nothing,Bool} = nothing)
    format in UNREGISTERED_SERIALIZERS && throw(SerializerDoesNotExist(string(format)))
    m = serializer_module(format)
    if m !== nothing
        f = serializer_module_function(m, :deserialize)
        f === nothing && throw(ArgumentError("$format is a serialization-only serializer"))
        items = try
            collect(Any, f(data; ignorenonexistent))
        catch e
            e isa Union{DeserializationError,InterruptException} && rethrow()
            throw(DeserializationError("not valid $format: $(sprint(showerror, e))"))
        end
        return items
    end
    format === :python && return data isa AbstractVector ? data : throw(ArgumentError("the python format reads a vector of dictionaries"))
    data isa AbstractString || throw(ArgumentError("deserialize(:$format, ...) reads a string"))
    format === :geojson && throw(ArgumentError("geojson is a serialization-only serializer"))
    items = try
            format === :json ? JSON.parse(data) :
            format === :jsonl ? [JSON.parse(l) for l in split(data, '\n') if !isempty(strip(l))] :
            format === :yaml ? something(parse_yaml(data), Any[]) :
            format === :xml ? xml_objects(data; ignorenonexistent) :
            throw(ArgumentError("unknown serialization format :$format (have $(join(serializer_formats(), ", ")))"))
    catch e
        e isa ArgumentError && startswith(e.msg, "unknown serialization format") && rethrow()
        e isa InterruptException && rethrow()
        throw(DeserializationError("not valid $format: $(sprint(showerror, e))"))
    end
    items isa AbstractVector || throw(DeserializationError("a fixture is a list of objects"))
    items
end

"""
    save!(d::DeserializedObject)

Write the object as it is (UPDATE its row, or INSERT it with its primary key) without `auto_now`,
then set its many-to-many values. `pre_save` and `post_save` get `raw = true` (as Django's: receivers
shouldn't read or change other rows, which may not be loaded yet).
"""
function save!(d::DeserializedObject)
    obj = d.object
    T = typeof(obj)
    data = (getfield(obj, :_data)::Dict{Symbol,Any})
    if data[:id] === nothing && !is_composite(T)
        Base.ScopedValues.with(() -> save_here!(obj), SAVE_RAW => true)   # no pk in the fixture: a new row (its signals say raw)
    else
        heard = has_receivers(pre_save, T) || has_receivers(post_save, T)
        created = heard && !is_composite(T) && !exists(filter(base_objects(T); id = data[:id]))
        heard && send(pre_save, T; instance = obj, created = created, update_fields = nothing, raw = true, database = current_alias())
        chain_ = reverse(vcat([concrete_model(T)], ancestors(T)))
        # a multi-table child's row alone, as Django's fixtures have it (its parents' rows are objects of their own): its
        # own table only, as Django's raw save (#425); a parent table is written when the fixture gives its fields
        own(M) = any(f -> f.name !== :id && !f.primary_key && attname(f) in d.given, modelmeta(M).fields)
        for M in chain_
            M === concrete_model(T) || d.given === nothing || own(M) || continue
            save_table!(M, data, M === chain_[1], false)
        end
        heard && send(post_save, T; instance = obj, created = created, update_fields = nothing, raw = true, database = current_alias())
    end
    # (its many-to-many values: m2m_changed says raw too, as Django's set_base(raw = True) from a fixture)
    Base.ScopedValues.with(SAVE_RAW => true) do
        for (name, refs) in d.m2m
            f = only(x for x in modelmeta(concrete_model(T)).m2m if x.name === name)
            set!(getproperty(obj, name), Any[resolve_ref(related_model(f), v) for v in refs])
        end
    end
    obj
end

# --- dumpdata / loaddata ------------------------------------------------------------------------------

"The models a `dumpdata` label stands for: `\"app\"` (its models) or `\"app.Model\"`."
function dump_models(label::AbstractString)
    occursin('.', label) && return [get_model(label)]
    ms = [T for T in all_models() if modelmeta(T).app == label && !modelmeta(T).proxy && model_in_use(T) && !(T <: AutoThrough)]
    isempty(ms) && throw(ImproperlyConfigured("no app '$label' with models"))
    ms
end

"Models in an order where referenced models come first (so fixtures load without dangling keys)."
function dependency_order(models)
    out, seen = Type[], Set{Any}()
    visit(T) = begin
        T in seen && return
        push!(seen, T)
        for f in all_fields(T)
            f.kind === :fk || continue
            R = concrete_model(related_model(f))
            R in models && R !== T && visit(R)
        end
        push!(out, T)
    end
    foreach(visit, models)
    out
end

"""
    natural_key_dependencies(::Type{T}) -> labels

The models (`"app.Model"`) whose objects must be loaded before `T`'s for its natural key to resolve (Django's
`natural_key.dependencies`): define a method next to `natural_key` and `get_by_natural_key`.
"""
natural_key_dependencies(@nospecialize(T::Type)) = String[]

"""
    sort_dependencies(models; allow_cycles = false) -> Vector

The models in an order that serializes each one's natural-key dependencies first (Django's
`serializers.sort_dependencies`): `natural_key_dependencies`, foreign keys to models with natural keys, and
automatic many-to-many relations to them. A cycle throws (`Can't resolve dependencies for ...`), unless
`allow_cycles`, which breaks it.
"""
function sort_dependencies(models; allow_cycles::Bool = false)
    ms = collect(Any, models)
    mset = Set{Any}(ms)
    deps = Tuple{Any,Vector{Any}}[]
    for T in ms
        d = Any[get_model(l) for l in natural_key_dependencies(T)]
        for f in all_fields(T)
            f.kind === :fk || continue
            R = related_model(f)
            has_natural_key(R) && R !== T && push!(d, R)
        end
        for f in modelmeta(concrete_model(T)).m2m
            through_model(f) <: AutoThrough || continue
            R = related_model(f)
            has_natural_key(R) && R !== T && push!(d, R)
        end
        push!(deps, (T, d))
    end
    reverse!(deps)
    out = Any[]
    while !isempty(deps)
        skipped = Tuple{Any,Vector{Any}}[]
        changed = false
        while !isempty(deps)
            T, d = pop!(deps)
            if all(x -> !(x in mset) || x in out, d)
                push!(out, T); changed = true
            else
                push!(skipped, (T, d))
            end
        end
        if !changed
            allow_cycles || throw(ErrorException("Can't resolve dependencies for " *
                join([model_label(T) for (T, _) in sort(skipped; by = x -> string(nameof(x[1])))], ", ") * " in serialized app list."))
            push!(out, pop!(skipped)[1])
        end
        deps = skipped
    end
    out
end

"""
    dumpdata(labels...; format = :json, indent = nothing, exclude = [], natural_foreign = false,
             natural_primary = false, output = nothing) -> String

Serialize every object of the given apps or `\"app.Model\"`s (all apps when none are given),
referenced models first. With `output`, also writes the file (compressed when its name ends
with .gz, .zip, .bz2, .lzma or .xz). `primary_keys` (one model only)
dumps just those objects (Django's `--pks`). The objects are those of each model's default queryset
(`objects`, as Django's default manager); `use_base_manager = true` dumps every row (`base_objects`, Django's `--all`).
"""
function dumpdata(labels::AbstractString...; database = nothing, kw...)
    with_db(() -> dumpdata_here(labels...; kw...), database)
end
function dumpdata_here(labels::AbstractString...; format = :json, indent = nothing, exclude = String[],
                       natural_foreign = false, natural_primary = false, output = nothing, primary_keys = nothing,
                       use_base_manager::Bool = false)
    primary_keys === nothing || (length(labels) == 1 && occursin('.', labels[1])) ||
        throw(ArgumentError("You can only use primary_keys with one model (\"app.Model\")"))
    models = isempty(labels) ?
        [T for T in all_models() if !modelmeta(T).proxy && model_in_use(T) && !(T <: AutoThrough)] :
        unique(vcat([dump_models(l) for l in labels]...))
    excl = Set(string.(exclude))
    filter!(T -> !(modelmeta(T).app in excl || model_label(T) in excl || serial_label(T) in excl), models)
    # (only the models the routers keep on this database, as Django's allow_migrate_model)
    db = current_alias()
    filter!(T -> migrate_allowed(db, modelmeta(T).app; model = T), models)
    objs = Any[]
    # with natural foreign keys, the objects they name first (Django's sort_dependencies, cycles allowed)
    for T in (natural_foreign ? sort_dependencies(dependency_order(models); allow_cycles = true) : dependency_order(models))
        qs = order_by(use_base_manager ? base_objects(T) : objects(T), "pk")
        primary_keys === nothing || (qs = filter(qs; pk__in = collect(primary_keys)))
        append!(objs, collect(qs))
    end
    s = serialize(format, objs; natural_foreign = natural_foreign, natural_primary = natural_primary, indent = indent)
    # (a file name ending .gz, .zip, .bz2, .lzma or .xz is written compressed, as Django's)
    output === nothing || write(output, output isa AbstractString ? compress_for(output, Vector{UInt8}(s)) : s)
    s
end

"Where `loaddata` looks for fixture files: FIXTURE_DIRS, then each installed app's `fixtures/` (only `app_label`'s, given one)."
fixture_dirs(app_label = nothing) = vcat(String[abspath(string(d)) for d in get(settings, :FIXTURE_DIRS, String[])],
    app_label === nothing ? app_dirs("fixtures") :
    get(settings, :APP_DIRS, true) ? String[d for a in installed_apps() if a.label == app_label for d in (app_dir(a, "fixtures"),) if d !== nothing] : String[])

function find_fixture(name::AbstractString, db::AbstractString = current_alias(); app_label = nothing)
    dirs = fixture_dirs(app_label)
    isfile(name) && return [abspath(name)]
    exts = fixture_extensions()
    found = String[]
    # name.json, or name.<database>.json for the database loaded into only (Django's database-specific fixtures);
    # name.json.gz and name.json.zip too (compressed), or name.zip for any format in it
    bare, z = strip_compression(name)
    zs = z === nothing ? ("", FIXTURE_COMPRESSIONS...) : (z,)
    cands = any(e -> endswith(bare, e), exts) ? [bare * z for z in zs] :
        [c * z for c in vcat([bare * e for e in exts], [bare * "." * db * e for e in exts]) for z in zs]
    for dir in dirs
        here = [joinpath(dir, c) for c in cands if isfile(joinpath(dir, c))]
        # one name in two formats in one directory: ambiguous (Django's CommandError)
        length(here) > 1 && throw(ArgumentError("Multiple fixtures named '$name' in '$dir'. Aborting."))
        append!(found, here)
    end
    if isempty(found)
        # a name with an extension that isn't a format (Django's CommandError)
        parts = rsplit(basename(name), '.'; limit = 2)
        length(parts) == 2 && !any(e -> e == "." * parts[2], exts) && any(d -> isfile(joinpath(d, name)), dirs) &&
            throw(ArgumentError("Problem installing fixture '$(parts[1])': $(parts[2]) is not a known serialization format."))
        throw(ArgumentError("No fixture named '$(first(splitext(basename(name))))' found. (Looked in: $(join(dirs, ", ")))"))
    end
    found
end

"""
    loaddata(fixtures...) -> Int

Load fixture files (paths, or names found in `fixture_dirs()`: `\"initial_data\"` finds
`initial_data.json`, `.jsonl`, `.yaml`, `.yml` or `.xml`, or one of those gzipped or zipped (`.json.gz`, `.json.zip`); one name in two
formats in one directory is an error) in one transaction; returns the number of objects. An unknown field or model is refused (a
`DeserializationError`, as Django's); `ignorenonexistent = true` skips them instead (Django's `--ignorenonexistent`). Objects with a primary key replace the row with
that key. `exclude` skips apps or `"app.Model"`s (Django's `--exclude`). On PostgreSQL the id sequences of
the models loaded move past the loaded ids, so new objects don't collide with them.
`database` loads into that database (else the current one), with `name.<database>.json` files too, and only
the objects of models the routers' `allow_migrate` keeps there (Django's `--database`). `app_label` looks in that
app's `fixtures/` only (and FIXTURE_DIRS; Django's `--app`); the name `"-"` reads a fixture from `stdin`, in
`format` (`:json`, `:xml`, ...; Django's `loaddata --format=json -`).
"""
loaddata(names::AbstractString...; kw...) = loaddata_counts(names...; kw...)[1]

# loaddata's (objects loaded, objects in the fixtures, fixture files)
function loaddata_counts(names::AbstractString...; database = nothing, kw...)
    with_db(() -> loaddata_here(names...; kw...), database)
end
function loaddata_here(names::AbstractString...; exclude = String[], ignorenonexistent::Union{Nothing,Bool} = nothing,
                       app_label = nothing, format = nothing, stdin = Base.stdin)
    n = total = files = 0
    db = current_alias()
    excl = Set(lowercase.(string.(exclude)))
    loaded = Set{Any}()
    mysql = backend() isa MySQLBackend
    try
        atomic() do
            # MySQL can't defer key checks to the commit: off while loading (forward references), then checked, as Django's
            mysql && execute("SET FOREIGN_KEY_CHECKS = 0")
            try
                for name in names, f in (name == "-" ? ["-"] : find_fixture(name, db; app_label))
                    files += 1
                    # ("-": the fixture from stdin, in `format`, as Django's)
                    (f == "-" && format === nothing) && throw(ArgumentError("--format must be specified when reading from stdin."))
                    items = f == "-" ? serial_items(Symbol(format), read(stdin, String); ignorenonexistent) :
                            serial_items(format === nothing ? fixture_format(f) : Symbol(format), fixture_text(f); ignorenonexistent)
                    here = 0
                    for item in items
                        d = deserialize_one(item; ignorenonexistent)
                        d === nothing && continue
                        here += 1
                        T = typeof(d.object)
                        (lowercase(modelmeta(T).app) in excl || serial_label(T) in excl) && continue
                        total += 1
                        migrate_allowed(db, modelmeta(T).app; model = T) || continue
                        try
                            save!(d)
                        catch e
                            e isa IntegrityError && !startswith(e.msg, "Problem installing") &&
                                throw(IntegrityError("Problem installing fixture '$f': $(e.msg)"))
                            rethrow()
                        end
                        push!(loaded, concrete_model(T)); foreach(A -> push!(loaded, A), ancestors(T))
                        n += 1
                    end
                    # (as Django's: a fixture with no objects is a warning, not an error)
                    here == 0 && @warn "No fixture data found for '$(first(splitext(basename(f))))'. (File format may be invalid.)"
                end
                mysql && check_foreign_keys(collect(loaded))
            finally
                mysql && execute("SET FOREIGN_KEY_CHECKS = 1")
            end
            foreach(execute, sequence_reset_sql(; models = collect(loaded)))
        end
    catch e
        # (a key to a row that isn't there shows when the transaction commits its deferred checks)
        e isa IntegrityError && !startswith(e.msg, "Problem installing") && throw(IntegrityError("Problem installing fixtures: $(e.msg)"))
        rethrow()
    end
    (n, total, files)
end

"""
The first row of these models whose foreign key points at no row, as an `IntegrityError` with Django's
check_constraints message (for MySQL, where loaddata turns the checks off).
"""
function check_foreign_keys(models)
    for T in models, f in modelmeta(T).fields
        (f.kind === :fk && f.db_constraint) || continue          # (a key without a constraint may point at nothing)
        R = related_model(f)
        t, rt = modelmeta(T).table, modelmeta(R).table
        col, rcol = column(f), target_column(f)
        rows = execute("SELECT a.$(qname(pk_colname(T))) AS pk, a.$(qname(col)) AS v FROM $(qname(t)) a LEFT JOIN $(qname(rt)) b " *
                       "ON b.$(qname(rcol)) = a.$(qname(col)) WHERE a.$(qname(col)) IS NOT NULL AND b.$(qname(rcol)) IS NULL LIMIT 1")
        isempty(rows) && continue
        throw(IntegrityError("The row in table '$t' with primary key '$(rows[1][:pk])' has an invalid foreign key: $t.$col contains a " *
                             "value '$(rows[1][:v])' that does not have a corresponding value in $rt.$rcol."))
    end
end

"""
    check_constraints(; table_names = nothing)

Throw an `IntegrityError` for the first row whose foreign key points at no row, in these tables (else every
table Juango manages): Django's `connection.check_constraints`, for data written with
`constraint_checks_disabled`. Keys with `db_constraint = false` aren't checked.
"""
function check_constraints(; table_names = nothing)
    names = table_names === nothing ? nothing : Set(string.(table_names))
    ms = [T for T in all_models() if model_in_use(T) && can_migrate(T) &&
          (names === nothing || modelmeta(T).table in names)]
    check_foreign_keys(ms)
end

"""
    constraint_checks_disabled(f)

Run `f()` with foreign key checks off where the database allows (Django's `connection.constraint_checks_disabled`):
MySQL turns them off for the connection; SQLite outside a transaction (inside one, as on PostgreSQL, Juango's keys
are checked only at the commit anyway). `check_constraints` checks the data afterwards.
"""
function constraint_checks_disabled(f)
    b = backend()
    if b isa MySQLBackend
        execute("SET FOREIGN_KEY_CHECKS = 0")
        try
            return f()
        finally
            execute("SET FOREIGN_KEY_CHECKS = 1")
        end
    elseif b isa SQLiteBackend && commit_holder().depth == 0      # (PRAGMA foreign_keys can't change inside a transaction)
        execute("PRAGMA foreign_keys = OFF")
        try
            return f()
        finally
            execute("PRAGMA foreign_keys = ON")
        end
    end
    f()
end

"""
    load_fixtures(names...)

Load fixtures in a test (as `loaddata`).
"""
load_fixtures(names::AbstractString...; kw...) = loaddata(names...; kw...)
