# Field kinds from other packages (JuangoGIS's :geometry and :raster). A package makes a kind with
# `Field(:mykind; related = ...)`, names it in `register_field_kind!(:mykind)` from its `__init__` (a registry
# filled while the package precompiles isn't saved), and adds methods for `Val{:mykind}` to the hooks below.
# Core only calls a hook for a registered kind, so the other fields pay one Set lookup.

"The field kinds that come from packages (see `register_field_kind!`)."
const EXTENSION_KINDS = Set{Symbol}()

"""
    register_field_kind!(kind::Symbol)

Make core call the field-kind hooks (`kind_to_db`, `kind_column_type`, ...) for fields of `kind`. Call it
from the package's `__init__` (and before its precompile workload uses the kind).
"""
register_field_kind!(kind::Symbol) = (push!(EXTENSION_KINDS, kind); nothing)

"Whether `k` is a package's field kind (one with hooks)."
extension_kind(k::Symbol) = !isempty(EXTENSION_KINDS) && k in EXTENSION_KINDS

# --- the hooks: each has a default that does what core does for a kind it doesn't know ---

"A value as the database takes it (`to_db`), or `NOTFOUND` to store it as it is."
kind_to_db(::Val, f, v) = NOTFOUND
"A database value as Julia's (`from_db`), or `NOTFOUND` to keep it."
kind_from_db(::Val, f, v) = NOTFOUND
"The `of` a field's schema column records (its type details: SRID, geometry type...), or nothing."
kind_column_of(::Val, f) = nothing
"The SQL type of a column of the kind (`of`: what `kind_column_of` recorded), or nothing for the backend's default."
kind_column_type(b, ::Val, of) = nothing
"The statements that index a column of the kind (`c` a schema `Column`; `ine` \"IF NOT EXISTS \" or \"\"), or nothing for a plain index."
kind_index_sql(b, ::Val, table, c, ine) = nothing
"The placeholder for a value in an INSERT or UPDATE (a function around `?`, such as a transform to the column's SRID)."
kind_placeholder(::Val, f, v) = "?"
"A lookup's `(sql, params)` on a column of the kind (`field__lookup = value`), or `NOTFOUND` for the generic lookups."
kind_lookup(::Val, c, f, col, lookup, value) = NOTFOUND
"""A lookup through a path after the field (`rast__0__contains`: a band of a raster), as `(sql, params)`, nothing when
it doesn't apply to the path's value, or `NOTFOUND` when the path isn't the kind's."""
kind_path_lookup(::Val, c, f, col, rest, lookup, value) = NOTFOUND
"A value assigned to a field of the kind (`obj.field = v`, a constructor's keyword) as the field keeps it (JuangoCMS:
a StreamField's stored JSON made a StreamValue), by default as it is."
kind_coerce(::Val, f, v) = v
"A value as the serializers write it (JSON, YAML, XML), or `NOTFOUND`."
kind_serial_value(::Val, f, v) = NOTFOUND
"A form's text for a field of the kind as `(value, nothing)` or `(nothing, errors)`, or `NOTFOUND` for text."
kind_form_value(::Val, fld, s) = NOTFOUND
"""A form's value for a field of the kind, as its widget read it (JuangoCMS: a StreamField's StreamValue), cleaned:
`(value, nothing)` or `(nothing, errors)`, or `NOTFOUND` to read it as text (`kind_form_value`)."""
kind_form_clean(::Val, fld, raw) = NOTFOUND
"A form field's input HTML (`val`: the bound or initial value), or nothing for a text input."
kind_widget(::Val, name, id, fld, val) = nothing
"""The attributes a field of the kind gives a widget that renders itself (Django's `Field.widget_attrs`; JuangoGIS: a
map widget's `geom_type`), as a Dict, or nothing."""
kind_widget_attrs(::Val, fld, w) = nothing
"""A serialization format from a package (`serialize(:geojson, objects; kw...)`): `Val(format)`'s method returns
the text; the default says the format is unknown."""
serialize_format(::Val{F}, objs; kw...) where {F} =
    throw(ArgumentError("unknown serialization format :$F (have $(join(serializer_formats(), ", ")))"))
"""
    serializer_formats() -> Vector{Symbol}

The formats `serialize` writes (Django's `get_serializer_formats`): core's, those packages add a
`serialize_format` method for (JuangoGIS's `:geojson`), then SERIALIZATION_MODULES' and `register_serializer`'s
(less those `unregister_serializer` took away).
"""
function serializer_formats()
    out = Symbol[SERIAL_FORMATS..., :python]
    for m in methods(serialize_format)
        sig = Base.unwrap_unionall(m.sig)
        length(sig.parameters) >= 2 || continue
        V = sig.parameters[2]
        V isa DataType && V <: Val && !isempty(V.parameters) && V.parameters[1] isa Symbol && push!(out, V.parameters[1])
    end
    mods = get(settings, :SERIALIZATION_MODULES, nothing)      # (SERIALIZATION_MODULES and register_serializer's)
    mods === nothing || append!(out, Symbol.(collect(keys(mods))))
    append!(out, keys(REGISTERED_SERIALIZERS))
    filter!(f -> !(f in UNREGISTERED_SERIALIZERS), unique!(out))
end
"""A feed's geometry as GeoRSS elements (feeds.jl's `georss_element`, for a value that isn't a point or box):
JuangoGIS's geometries."""
georss_geometry(geom, w3c::Bool) = throw(ArgumentError("Geometry type \"$(typeof(geom))\" not supported."))
