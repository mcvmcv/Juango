# YAML and XML fixtures -----------------------------------------------------------------------------------
#
# Django's other two serialization formats:
#
#     serialize(:yaml, objects(Post))          - model: blog.post
#                                                pk: 1
#                                                fields:
#                                                  title: Hello
#                                                  pub_date: 2006-06-16 11:00:00
#                                                  tags:
#                                                  - 1
#                                                  - 2
#
#     serialize(:xml, objects(Post))           <django-objects version="1.0">
#                                                <object model="blog.post" pk="1">
#                                                  <field name="title" type="CharField">Hello</field> ...
#
# Both convert to and from the same dicts as the JSON format, so natural keys and every field type work the
# same way. YAML is read by YAML.jl and XML by libxml2 (EzXML.jl). The writers are Juango's, to give the text
# Django's serializers give (PyYAML's block style, Django's XML layout), which the packages' writers don't.

# --- YAML writer (as PyYAML's safe_dump: block style, unicode, keys in the model's order) ---

# (the plain scalars YAML 1.1 resolves to something other than a string, as PyYAML's resolver: written quoted)
const YAML_IMPLICIT = [
    r"^(?:yes|Yes|YES|no|No|NO|true|True|TRUE|false|False|FALSE|on|On|ON|off|Off|OFF)$",
    r"^(?:[-+]?(?:[0-9][0-9_]*)\.[0-9_]*(?:[eE][-+]?[0-9]+)?|\.[0-9][0-9_]*(?:[eE][-+]?[0-9]+)?|[-+]?[0-9][0-9_]*(?::[0-5]?[0-9])+\.[0-9_]*|[-+]?\.(?:inf|Inf|INF)|\.(?:nan|NaN|NAN)|[-+]?[0-9]+[eE][-+]?[0-9]+)$",
    r"^(?:[-+]?0b[0-1_]+|[-+]?0[0-7_]+|[-+]?(?:0|[1-9][0-9_]*)|[-+]?0x[0-9a-fA-F_]+|[-+]?0o[0-7]+|[-+]?[1-9][0-9_]*(?::[0-5]?[0-9])+)$",
    r"^(?:~|null|Null|NULL|<<|=)$",
    r"^(?:[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]|[0-9][0-9][0-9][0-9]-[0-9][0-9]?-[0-9][0-9]?(?:[Tt]|[ \t]+)[0-9][0-9]?:[0-9][0-9]:[0-9][0-9](?:\.[0-9]*)?(?:[ \t]*(?:Z|[-+][0-9][0-9]?(?::[0-9][0-9])?))?)$",
]

"Whether a string can be written as a plain YAML scalar and read back as that string."
function yaml_plain_ok(s::AbstractString)
    isempty(s) && return false
    (isspace(first(s)) || isspace(last(s))) && return false
    occursin(r"[\x00-\x1f\x7f\u0085\u2028\u2029\ufeff]", s) && return false     # (line breaks, tabs, control characters)
    c = first(s)
    c in ('#', ',', '[', ']', '{', '}', '&', '*', '!', '|', '>', '\'', '"', '%', '@', '`') && return false
    c in ('-', '?', ':') && (length(s) == 1 || isspace(s[nextind(s, 1)])) && return false
    (occursin(": ", s) || occursin(" #", s) || endswith(s, ':')) && return false
    !any(r -> occursin(r, s), YAML_IMPLICIT)
end

"A string as a YAML scalar: plain when it can be, else single-quoted ('' for a quote), or double-quoted with escapes."
function yaml_string(io::IO, s::AbstractString)
    if yaml_plain_ok(s)
        print(io, s)
    elseif !occursin(r"[\x00-\x1f\x7f\u0085\u2028\u2029\ufeff]", s)
        print(io, '\'', replace(s, "'" => "''"), '\'')
    else
        JSON.json(io, String(s))                  # (a JSON string is a YAML double-quoted scalar)
    end
end

"A float as Python's repr, as PyYAML writes it: `3.4`, `1000000.0`, `1.0e+20`, `.inf`."
function yaml_float(x::AbstractFloat)
    isnan(x) && return ".nan"
    isinf(x) && return x > 0 ? ".inf" : "-.inf"
    sgn = signbit(x) ? "-" : ""
    s = string(abs(Float64(x)))
    m, e = occursin('e', s) ? (split(s, 'e')[1], parse(Int, split(s, 'e')[2])) : (s, 0)
    ip, fp = occursin('.', m) ? split(m, '.') : (m, "")
    digits = ip * fp
    point = length(ip) + e                        # the decimal point after this many digits
    k = findfirst(!=('0'), digits)
    k === nothing && return sgn * "0.0"
    point -= k - 1
    digits = rstrip(digits[k:end], '0')
    ex = point - 1
    if -4 <= ex < 16
        point <= 0 ? sgn * "0." * "0"^(-point) * digits :
        point >= length(digits) ? sgn * digits * "0"^(point - length(digits)) * ".0" :
        sgn * digits[1:point] * "." * digits[point+1:end]
    else
        sgn * (length(digits) == 1 ? digits * ".0" : digits[1:1] * "." * digits[2:end]) * "e" * (ex < 0 ? "-" : "+") * lpad(abs(ex), 2, '0')
    end
end

"A datetime from the JSON format (`2006-06-16T13:00:11.345Z`) as PyYAML writes one (`2006-06-16 13:00:11.345000+00:00`)."
function yaml_datetime(s::AbstractString)
    m = match(r"^(\d{4}-\d\d-\d\d)T(\d\d:\d\d:\d\d)(?:\.(\d+))?(Z|[-+]\d\d:\d\d)?$", s)
    m === nothing && return nothing
    m[1] * " " * m[2] * (m[3] === nothing ? "" : "." * rpad(m[3][1:min(end, 6)], 6, '0')) *
        (m[4] === nothing ? "" : m[4] == "Z" ? "+00:00" : m[4])
end

"A scalar as YAML (a collection: flow style)."
function yaml_value(io::IO, v)
    if v === nothing
        print(io, "null")
    elseif v isa Bool
        print(io, v ? "true" : "false")
    elseif v isa Integer
        print(io, v)
    elseif v isa AbstractFloat
        print(io, yaml_float(v))
    elseif v isa Date
        print(io, v)
    elseif v isa DateTime
        print(io, yaml_datetime(string(v)))
    elseif v isa AbstractString
        yaml_string(io, v)
    elseif v isa AbstractVector
        print(io, '[')
        for (i, x) in enumerate(v)
            i > 1 && print(io, ", ")
            yaml_value(io, x)
        end
        print(io, ']')
    elseif v isa AbstractDict
        print(io, '{')
        for (i, (k, x)) in enumerate(v)
            i > 1 && print(io, ", ")
            yaml_string(io, string(k)); print(io, ": "); yaml_value(io, x)
        end
        print(io, '}')
    else
        yaml_string(io, string(v))
    end
end

yaml_block_collection(v) = (v isa AbstractVector || v isa AbstractDict) && !isempty(v)

"The entries of a mapping in block style, each line indented by `ind` spaces (`first` false: the first already indented)."
function yaml_block_map(io::IO, d::AbstractDict, ind::Int; first::Bool = true, kinds = nothing)
    for (i, (k, v)) in enumerate(d)
        (first || i > 1) && print(io, ' '^ind)
        yaml_string(io, string(k))
        kind = kinds === nothing ? nothing : get(kinds, string(k), nothing)
        if yaml_block_collection(v)
            print(io, ":\n")
            v isa AbstractVector ? yaml_block_seq(io, v, ind) : yaml_block_map(io, v, ind + 2)
        else
            print(io, ": ")
            dt = kind === :datetime && v isa AbstractString ? yaml_datetime(v) : nothing
            if dt !== nothing                              # (a timestamp, as PyYAML writes a datetime)
                print(io, dt)
            elseif kind === :date && v isa AbstractString && occursin(r"^\d{4}-\d\d-\d\d$", v)
                print(io, v)
            else
                yaml_value(io, v)
            end
            print(io, '\n')
        end
    end
end

"A sequence in block style, its `- ` at `ind` spaces (PyYAML doesn't indent a sequence inside a mapping)."
function yaml_block_seq(io::IO, xs::AbstractVector, ind::Int)
    for x in xs
        print(io, ' '^ind, "- ")
        if x isa AbstractDict && !isempty(x)
            yaml_block_map(io, x, ind + 2; first = false)
        elseif x isa AbstractVector && !isempty(x)
            print(io, '\n'); yaml_block_seq(io, x, ind + 2)
        else
            yaml_value(io, x); print(io, '\n')
        end
    end
end

"The field kinds of `obj`'s model by name (`\"pub_date\" => :datetime`), for the YAML of datetimes and dates."
Base.@nospecializeinfer function yaml_field_kinds(@nospecialize(obj))
    obj isa Model || return nothing
    T = typeof(obj)
    Dict{String,Symbol}(string(f.name) => f.kind for f in all_fields(T))
end

"""
    yaml_dump(ds, objs = nothing) -> String

The JSON format's dicts as YAML, the text Django's YAML serializer (PyYAML) writes; with the objects, a datetime
field's value is a YAML timestamp (`2006-06-16 11:00:00`) and a date field's a date, as Django's.
"""
function yaml_dump(ds::AbstractVector{<:AbstractDict}, objs = nothing)
    isempty(ds) && return "[]\n"
    io = IOBuffer()
    for (i, d) in enumerate(ds)
        kinds = objs === nothing ? nothing : yaml_field_kinds(objs[i])
        print(io, "- model: "); yaml_string(io, string(d["model"])); print(io, '\n')
        if haskey(d, "pk")
            print(io, "  pk:")
            pk = d["pk"]
            yaml_block_collection(pk) ? (print(io, '\n'); yaml_block_seq(io, pk, 2)) : (print(io, ' '); yaml_value(io, pk); print(io, '\n'))
        end
        fs = d["fields"]
        if isempty(fs)
            print(io, "  fields: {}\n")
        else
            print(io, "  fields:\n")
            yaml_block_map(io, fs, 4; kinds = kinds)       # (the model's field order, as Django)
        end
    end
    take_string!(io)
end

# --- YAML reader (YAML.jl) ---

struct YAMLError <: Exception
    msg::String
end
Base.showerror(io::IO, e::YAMLError) = print(io, "YAMLError: ", e.msg)

# (a timestamp is kept as the text written, its offset with it, for the field to parse: YAML.jl's DateTime drops it)
yaml_timestamp_text(c, node) = YAML.construct_scalar(c, node)
const YAML_CONSTRUCTORS = Dict{String,Function}("tag:yaml.org,2002:timestamp" => yaml_timestamp_text)

"""
    parse_yaml(src) -> value

Parse a YAML document with YAML.jl (its safe constructors: no language-specific tags) into `Vector{Any}`,
`Dict{String,Any}` and scalars; a timestamp is its text. A YAMLError if it isn't valid YAML; `nothing` for an
empty document.
"""
function parse_yaml(src::AbstractString)
    v = try
        YAML.load(String(src), YAML_CONSTRUCTORS; dicttype = Dict{String,Any})
    catch e
        e isa InterruptException && rethrow()
        throw(YAMLError(sprint(showerror, e)))
    end
    yaml_string_keys(v)
end
yaml_string_keys(v) = v
yaml_string_keys(v::AbstractVector) = Any[yaml_string_keys(x) for x in v]
yaml_string_keys(d::AbstractDict) = Dict{String,Any}(string(k) => yaml_string_keys(x) for (k, x) in d)

# --- XML writer ---

const XML_JSON_KINDS = (:json, :array, :hstore, :intrange, :daterange, :datetimerange, :decimalrange)

"Django's field type names, for the XML `type` attribute."
xml_type(f::Field) = get(XML_TYPE_NAMES, f.kind, titlecase(string(f.kind)) * "Field")
const XML_TYPE_NAMES = Dict(:char => "CharField", :text => "TextField", :int => "IntegerField", :float => "FloatField",
                            :bool => "BooleanField", :date => "DateField", :datetime => "DateTimeField",
                            :email => "EmailField", :slug => "SlugField", :url => "URLField", :json => "JSONField",
                            :uuid => "UUIDField", :file => "FileField", :image => "ImageField", :array => "ArrayField",
                            :hstore => "HStoreField", :citext => "CICharField", :geometry => "GeometryField", :raster => "RasterField",
                            :intrange => "BigIntegerRangeField", :daterange => "DateRangeField",
                            :datetimerange => "DateTimeRangeField", :decimalrange => "DecimalRangeField", :decimal => "DecimalField", :time => "TimeField",
                            :duration => "DurationField", :bigint => "BigIntegerField", :smallint => "SmallIntegerField",
                            :posint => "PositiveIntegerField", :posbigint => "PositiveBigIntegerField",
                            :possmallint => "PositiveSmallIntegerField", :binary => "BinaryField",
                            :ipaddress => "GenericIPAddressField", :filepath => "FilePathField")

function xml_text(f::Field, v)
    v isa Bool && return v ? "True" : "False"
    f.kind in XML_JSON_KINDS && return JSON.json(v)
    string(v)
end

function xml_ref(io::IO, v)
    if v isa AbstractVector                   # a natural key
        foreach(x -> print(io, "<natural>", xml_escape(string(x)), "</natural>"), v)
    else
        print(io, xml_escape(string(v)))
    end
end

function xml_dump(ds::AbstractVector{<:AbstractDict}, objs; indent = nothing)
    io = IOBuffer()
    nl(level) = indent === nothing ? nothing : print(io, '\n', ' '^(indent * level))
    print(io, "<?xml version=\"1.0\" encoding=\"utf-8\"?>\n<django-objects version=\"1.0\">")
    for (d, obj) in zip(ds, objs)
        T = typeof(obj)
        nl(1)
        print(io, "<object model=\"", d["model"], '"')
        # (a composite key as Django writes it: pk='["1", "1"]')
        haskey(d, "pk") && d["pk"] !== nothing && (d["pk"] isa AbstractVector ?
            print(io, " pk='[", join(["\"" * replace(string(x), "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", "'" => "&apos;", "\"" => "\\\"") * "\""
                                      for x in d["pk"]], ", "), "]'") :
            print(io, " pk=\"", xml_escape(string(d["pk"])), '"'))
        print(io, '>')
        fs = d["fields"]
        m2m = Set(f.name for f in modelmeta(concrete_model(T)).m2m)
        for f in vcat(all_fields(T), modelmeta(concrete_model(T)).m2m)
            k = string(f.name)
            haskey(fs, k) || continue
            v = fs[k]
            nl(2)
            if f.name in m2m
                print(io, "<field name=\"", k, "\" rel=\"ManyToManyRel\" to=\"", serial_label(related_model(f)), "\">")
                foreach(x -> (x isa AbstractVector ? (print(io, "<object>"); xml_ref(io, x); print(io, "</object>")) :
                                                     print(io, "<object pk=\"", xml_escape(string(x)), "\"></object>")), v)
            elseif f.kind === :fk
                print(io, "<field name=\"", k, "\" rel=\"ManyToOneRel\" to=\"", serial_label(related_model(f)), "\">")
                v === nothing ? print(io, "<None></None>") : xml_ref(io, v)
            else
                print(io, "<field name=\"", k, "\" type=\"", xml_type(f), "\">")
                v === nothing ? print(io, "<None></None>") : print(io, xml_escape(xml_text(f, v)))
            end
            print(io, "</field>")
        end
        nl(1)
        print(io, "</object>")
    end
    indent === nothing || print(io, '\n')
    print(io, "</django-objects>\n")
    take_string!(io)
end

# --- XML reader (libxml2, through EzXML.jl: `libxml_tree`) ---

struct XMLElement
    tag::String
    attrs::Dict{String,String}
    children::Vector{Any}          # XMLElement or String
end
xml_text(e::XMLElement) = join(c for c in e.children if c isa String)
xml_elements(e::XMLElement, tag) = [c for c in e.children if c isa XMLElement && c.tag == tag]

"""
    parse_xml(src) -> XMLElement

Parse an XML document with libxml2 into its root element: tags and attribute names with their prefix (`gml:Point`),
children the elements and text in order. No DTD is loaded and no external entity read. An ArgumentError if it
isn't well-formed or has no root element.
"""
function parse_xml(src::AbstractString)
    root = libxml_tree((tag, attrs, children) -> XMLElement(tag, attrs, children), src)
    root === nothing && throw(ArgumentError("an XML document needs one root element"))
    root
end

"A field's text from XML as the JSON format would have it."
function xml_field_value(f::Field, s::AbstractString)
    k = f.kind
    k === :bool && return s in ("True", "true", "1", "t")
    k in INT_KINDS && return parse(Int, s)
    k === :float && return parse(Float64, s)
    k in XML_JSON_KINDS && k !== :json && return JSON.parse(s)
    String(s)
end

xml_ref_value(e::XMLElement) = (nat = xml_elements(e, "natural"); isempty(nat) ? xml_text(e) : Any[xml_text(x) for x in nat])
function xml_pk(R::Type, s::AbstractString)
    is_auto_pk(pk_kind(R)) ? parse(Int, s) : pk_kind(R) === :composite ? JSON.parse(s) : s
end

"The JSON-format dicts for a `<django-objects>` document."
function xml_objects(src::AbstractString; ignorenonexistent::Union{Nothing,Bool} = nothing)
    root = parse_xml(src)
    out = Dict{String,Any}[]
    root.tag == "django-objects" || return out           # (no <object>s: no objects, as Django's reader finds none)
    for o in xml_elements(root, "object")
        T = try
            get_model(o.attrs["model"])
        catch e
            (ignorenonexistent === true && e isa ImproperlyConfigured) || rethrow()
            continue                                      # (a model that's gone, with ignorenonexistent)
        end
        d = Dict{String,Any}("model" => o.attrs["model"])
        haskey(o.attrs, "pk") && (d["pk"] = xml_pk(T, o.attrs["pk"]))
        fs = Dict{String,Any}()
        byname = Dict(string(f.name) => f for f in vcat(all_fields(T), modelmeta(concrete_model(T)).m2m))
        for fe in xml_elements(o, "field")
            name = fe.attrs["name"]
            f = get(byname, name, nothing)
            f === nothing && ignorenonexistent === true && continue
            f === nothing && throw(ArgumentError("$(nameof(T)) has no field '$name'"))
            rel = get(fe.attrs, "rel", "")
            fs[name] = if !isempty(xml_elements(fe, "None"))
                nothing
            elseif rel == "ManyToManyRel"
                R = related_model(f)
                Any[haskey(x.attrs, "pk") ? xml_pk(R, x.attrs["pk"]) : xml_ref_value(x) for x in xml_elements(fe, "object")]
            elseif rel == "ManyToOneRel" || f.kind === :fk
                v = xml_ref_value(fe)
                v isa AbstractString ? xml_pk(related_model(f), v) : v
            else
                xml_field_value(f, xml_text(fe))
            end
        end
        d["fields"] = fs
        push!(out, d)
    end
    out
end
