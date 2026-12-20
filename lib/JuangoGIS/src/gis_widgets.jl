# --- the map widgets (Django's BaseGeometryWidget, OpenLayersWidget, OSMWidget) and GISModelAdmin (#546) ----------
#
#     PolygonField(widget = OSMWidget(attrs = Dict("default_lat" => -41.29, "default_lon" => 174.78, "default_zoom" => 10)))
#     Admin.register!(City; GISModelAdmin(gis_widget_kwargs = Dict(:attrs => Dict("default_zoom" => 8)))...)
#
# Each draws and edits points, lines and polygons (and their Multi and collection forms) on a Leaflet map with
# map_widget.js: plain JavaScript on Leaflet's core, which the widget loads from unpkg as the default widget always did.

include_dependency(joinpath(@__DIR__, "map_widget.js"))
"The map widget's script (map_widget.js), sent with each widget (it defines itself once)."
const MAP_WIDGET_JS = read(joinpath(@__DIR__, "map_widget.js"), String)
const LEAFLET = "https://unpkg.com/leaflet@1.9.4/dist"

"A map widget for geometry fields (Django's `BaseGeometryWidget` and its subclasses)."
abstract type GeometryMapWidget <: Juango.AbstractWidget end

for T in (:BaseGeometryWidget, :OpenLayersWidget, :OSMWidget)
    @eval mutable struct $T <: GeometryMapWidget
        base::Juango.Textarea
        attrs::Dict{String,Any}           # Django's widget.attrs: base_layer, geom_type, map_srid, display_raw, ...
        supports_3d::Bool
        max_geom_collections::Int
    end
end
function geo_map_widget(T, defaults, attrs, supports_3d, max_geom_collections)
    a = Dict{String,Any}(defaults)
    attrs === nothing || for (k, v) in pairs(attrs)
        a[string(k)] = v
    end
    T(Juango.Textarea(), a, supports_3d, max_geom_collections)
end
const GEO_WIDGET_DEFAULTS = Pair{String,Any}["base_layer" => nothing, "geom_type" => "GEOMETRY", "map_srid" => 4326, "display_raw" => false]

"""
    BaseGeometryWidget(attrs = nothing; supports_3d = false, max_geom_collections = 198)

Django's `BaseGeometryWidget`: a map whose textarea holds the geometry as WKT in `map_srid`. Its `attrs` are the
map's options: `geom_type` (the field sets it), `map_srid` (4326), `display_raw` (show the textarea: false),
`base_layer` (`"osm"`, `"nasaWorldview"`, or a tile URL with `{z}/{x}/{y}`; OpenStreetMap when `nothing`) and
`default_lat`, `default_lon`, `default_zoom` (where an empty map starts). Input without an SRID is in `map_srid`.
"""
BaseGeometryWidget(attrs_ = nothing; attrs = attrs_, supports_3d::Bool = false, max_geom_collections::Integer = MAX_GEOM_COLLECTIONS) =
    geo_map_widget(BaseGeometryWidget, GEO_WIDGET_DEFAULTS, attrs, supports_3d, max_geom_collections)
"""
    OpenLayersWidget(attrs = nothing; ...)

Django's `OpenLayersWidget` (the default widget of Django's geometry form fields): `base_layer = "nasaWorldview"`,
`map_srid = 3857`, the textarea holding GeoJSON in `map_srid`. Juango draws it with Leaflet, not OpenLayers.
"""
OpenLayersWidget(attrs_ = nothing; attrs = attrs_, supports_3d::Bool = false, max_geom_collections::Integer = MAX_GEOM_COLLECTIONS) =
    geo_map_widget(OpenLayersWidget, vcat(GEO_WIDGET_DEFAULTS, ["base_layer" => "nasaWorldview", "map_srid" => 3857]), attrs,
                   supports_3d, max_geom_collections)
"""
    OSMWidget(attrs = nothing; ...)

Django's `OSMWidget` (GISModelAdmin's): an `OpenLayersWidget` on OpenStreetMap (`base_layer = "osm"`), starting at
`default_lon = 5`, `default_lat = 47`, `default_zoom = 12` unless `attrs` says.
"""
OSMWidget(attrs_ = nothing; attrs = attrs_, supports_3d::Bool = false, max_geom_collections::Integer = MAX_GEOM_COLLECTIONS) =
    geo_map_widget(OSMWidget, vcat(GEO_WIDGET_DEFAULTS, ["base_layer" => "osm", "map_srid" => 3857, "default_lon" => 5,
                                                         "default_lat" => 47, "default_zoom" => 12]), attrs, supports_3d, max_geom_collections)
Base.copy(w::T) where {T<:GeometryMapWidget} = T(copy(w.base), copy(w.attrs), w.supports_3d, w.max_geom_collections)

"A map widget's `map_srid`."
map_srid(w::GeometryMapWidget) = (v = get(w.attrs, "map_srid", 4326); v isa Integer ? Int(v) : something(tryparse(Int, string(v)), 4326))
"The SRID of a form field's input without one: its map widget's `map_srid`, else nothing (the field's own)."
widget_input_srid(w::GeometryMapWidget) = map_srid(w)
widget_input_srid(w) = nothing

"Django's geom_name: OGR's name of a geometry type (\"Point\", \"MultiPolygon\"), \"Geometry\" for any, nothing for no type."
function geo_type_name(t)
    s = uppercase(string(t))
    s = endswith(s, "Z") ? s[1:end-1] : s
    s in ("GEOMETRY", "UNKNOWN") && return "Geometry"
    get(Dict("POINT" => "Point", "LINESTRING" => "LineString", "POLYGON" => "Polygon", "MULTIPOINT" => "MultiPoint",
             "MULTILINESTRING" => "MultiLineString", "MULTIPOLYGON" => "MultiPolygon", "GEOMETRYCOLLECTION" => "GeometryCollection"), s, nothing)
end
geo_type_name_or_any(t) = something(geo_type_name(t), "Geometry")

"""
    widget_serialize(widget, geometry) -> String

The textarea's text for a geometry (Django's `serialize`): WKT for `BaseGeometryWidget`, GeoJSON for the others;
\"\" for none.
"""
widget_serialize(w::GeometryMapWidget, g) = g === nothing ? "" : wkt(g)
widget_serialize(w::Union{OpenLayersWidget,OSMWidget}, g) = g === nothing ? "" : JSON.json(geojson(g))

"""
    widget_deserialize(widget, text) -> Geometry or nothing

A geometry from the textarea's text (Django's `deserialize`): WKT, EWKT, (E)WKB hex or GeoJSON, in `map_srid` unless
it says; `nothing`, with an error logged, when it isn't one.
"""
function widget_deserialize(w::GeometryMapWidget, value::AbstractString)
    s = strip(value)
    srid = map_srid(w)
    try
        if startswith(s, "{")
            d = JSON.parse(s)
            geojson_check_crs(d)
            g = from_geojson(d; max_geom_collections = w.max_geom_collections)
            return haskey(d, "crs") ? g : with_srid(g, srid)       # (GeoJSON in the map's SRID, as Django's OpenLayersWidget)
        end
        occursin(r"^[0-9A-Fa-f]+$", s) && return parse_wkb(s; srid = srid, max_geom_collections = w.max_geom_collections)
        return parse_wkt(s; srid = srid, max_geom_collections = w.max_geom_collections)
    catch e
        e isa BadRequest && rethrow()
        trimmed = length(value) > 4096 ? first(value, 4096) * "… <trimmed $(length(value) - 4096) chars out of $(length(value))>" : value
        msg = e isa Exception ? sprint(showerror, e) : string(e)
        @error "Error creating geometry from value '$(escape_string(trimmed))' (String input unrecognized as WKT EWKT, and HEXEWKB.)" _group = :gis exception = msg
        return nothing
    end
end

function Juango.get_context(w::GeometryMapWidget, name, value, attrs = nothing)
    a = Dict{String,Any}(w.attrs)
    attrs === nothing || merge!(a, Juango.widget_attrs_dict(attrs))
    g = value isa Geometry ? value : value isa AbstractString && !isempty(strip(value)) ? widget_deserialize(w, value) : nothing
    ms = map_srid(w)
    if g !== nothing && g.srid > 0 && g.srid != ms
        g = try
            transform_geometry(g, ms)
        catch e
            @error "Error transforming geometry from srid '$(g.srid)' to srid '$ms' ($(sprint(showerror, e)))" _group = :gis
            g
        end
    end
    # (the field's type; Django names the widget's own when what's given isn't a type)
    a["geom_name"] = something(geo_type_name(get(a, "geom_type", "GEOMETRY")), geo_type_name(get(w.attrs, "geom_type", "GEOMETRY")), "Geometry")
    b = Juango.builtin_widget(w)
    Dict{String,Any}("widget" => Dict{String,Any}("name" => name, "is_hidden" => false, "required" => b.is_required, "value" => value,
                                                  "attrs" => a, "template_name" => "gis/openlayers.html"),
                     "serialized" => widget_serialize(w, g), "geometry" => g)
end

Juango.render(w::GeometryMapWidget, name::AbstractString, value = nothing; attrs = nothing, renderer = nothing) =
    Juango.SafeString(map_widget_html(Juango.get_context(w, name, value, attrs), w))

"A geometry as GeoJSON in longitude/latitude for the map (data-initial), or nothing when it can't be put there."
function map_initial_geojson(g)
    g === nothing && return nothing
    try
        g.srid > 0 && g.srid != 4326 && (g = transform_geometry(g, 4326))
        JSON.json(geojson(g))
    catch
        nothing
    end
end

"JSON in a `<script type=\"application/json\">` (Django's json_script)."
json_script_html(v, id) = "<script id=\"" * escape_html(id) * "\" type=\"application/json\">" *
    replace(Juango.py_json(v), "<" => "\\u003C", ">" => "\\u003E", "&" => "\\u0026") * "</script>"

"""
The script that starts the map in `wrapper_id`: Leaflet loaded once for the page (a second copy would replace the
first's classes under the maps already made), then the map; the textarea shown instead when Leaflet doesn't load.
"""
map_widget_script(wrapper_id) = "<script>" * MAP_WIDGET_JS * "(function(){var w = document.getElementById(\"" * wrapper_id * "\");" *
    " function go() { if (!window.L) { w.querySelector(\".geo-map\").style.display = \"none\"; w.querySelector(\"textarea\").hidden = false; return; }" *
    " JuangoMapWidget.init(w); }" *
    " if (window.L) return go(); var q = window.JuangoLeafletQueue; if (q && q.done) return go();" *
    " if (!q) { q = window.JuangoLeafletQueue = []; var s = document.createElement(\"script\"); s.src = \"$LEAFLET/leaflet.js\";" *
    " s.onload = s.onerror = function () { q.done = true; q.forEach(function (f) { f(); }); }; document.head.appendChild(s); }" *
    " q.push(go); })();</script>"

# Django's gis/openlayers.html, with the map drawn by Leaflet
function map_widget_html(ctx, w::GeometryMapWidget)
    wd = ctx["widget"]
    a = wd["attrs"]
    id = string(get(a, "id", "id_" * wd["name"]))
    raw = get(a, "display_raw", false) in (true, "true", "True", 1)
    disabled = get(a, "disabled", false) !== false
    fmt = w isa Union{OpenLayersWidget,OSMWidget} ? "geojson" : "wkt"
    init = map_initial_geojson(ctx["geometry"])
    io = IOBuffer()
    print(io, "<div id=\"", escape_html(id), "_div_map\" class=\"dj_map_wrapper geo-map-wrapper\" data-format=\"", fmt, "\"",
          init === nothing ? "" : " data-initial=\"" * escape_html(init) * "\"",
          (ctx["geometry"] !== nothing && hasz(ctx["geometry"]) && !w.supports_3d) || disabled ? " data-editable=\"false\"" : "", ">\n")
    print(io, "<link rel=\"stylesheet\" href=\"$LEAFLET/leaflet.css\">\n")
    print(io, "<div id=\"", escape_html(id), "_map\" class=\"dj_map geo-map\" style=\"width:600px;max-width:100%;height:400px\"></div>\n")
    disabled || print(io, "<span class=\"clear_features\"><a href=\"\">", escape_html(gettext("Delete all Features")), "</a></span>\n")
    raw && print(io, "<p>", escape_html(gettext("Debugging window (serialized value)")), "</p>\n")
    print(io, "<textarea id=\"", escape_html(id), "\" class=\"vSerializedField required\" cols=\"150\" rows=\"10\" name=\"",
          escape_html(wd["name"]), "\"", raw ? "" : " hidden", disabled ? " disabled" : "", ">", escape_html(ctx["serialized"]), "</textarea>\n")
    opts = Dict{String,Any}(k => v for (k, v) in a if !(k in ("disabled", "aria-invalid", "aria-describedby")))
    print(io, json_script_html(opts, id * "_mapwidget_options"), "\n")
    print(io, map_widget_script(id * "_div_map"), "\n</div>")
    String(take!(io))
end

"""
A geometry field's widget when it has no map widget of its own (the forms' and ModelAdmin's): the map, its textarea
shown, holding EWKT (`SRID=4326;POINT(...)` as drawn; WKT or GeoJSON typed in is in the field's SRID). Its `Widget`'s
attrs set where an empty map starts (`default_lat`, `default_lon`, `default_zoom`: 0, 0, 1) and `base_layer`. A 3D
field's map shows its geometry without editing it (its Zs would be lost).
"""
function geometry_widget(name, id, f::Field, val)
    t, srid, _ = geo_spec(f)
    g = val isa Geometry ? val : nothing
    text = g === nothing ? (val === nothing ? "" : string(val)) : ewkt(g)
    wa = f.widget isa Widget ? f.widget.attrs : Dict{String,String}()
    num(k, d) = (v = tryparse(Float64, get(wa, k, "")); v === nothing ? d : v)
    lat, lon, zoom = num("default_lat", 0.0), num("default_lon", 0.0), num("default_zoom", 1.0)
    if g === nothing && val isa AbstractString && !isempty(strip(val))
        g = try parse_geometry_input(f, val) catch; nothing end         # (the map shows what was typed, when it's a geometry)
    end
    init = map_initial_geojson(g)
    opts = Dict{String,Any}("geom_type" => geo_base_type(t), "geom_name" => geo_type_name_or_any(geo_base_type(t)), "map_srid" => 4326,
                            "display_raw" => true, "base_layer" => get(wa, "base_layer", "osm"), "default_lat" => lat,
                            "default_lon" => lon, "default_zoom" => zoom, "id" => id)
    editable = geo_dim(f) == 2
    """<div id="$(id)_div_map" class="geo-widget geo-map-wrapper" data-format="ewkt"$(init === nothing ? "" : " data-initial=\"" * escape_html(init) * "\"")$(editable ? "" : " data-editable=\"false\"")>
    <link rel="stylesheet" href="$LEAFLET/leaflet.css">
    <div id="$(id)_map" class="geo-map" style="height:300px;margin-bottom:6px;border:1px solid var(--border, #ccc)"
         data-geom-type="$(t)" data-srid="$(srid)" data-default-lat="$(fmtnum(lat))" data-default-lon="$(fmtnum(lon))" data-default-zoom="$(fmtnum(zoom))"></div>
    $(editable ? "<span class=\"clear_features\"><a href=\"\">" * escape_html(gettext("Delete all Features")) * "</a></span><br>" : "")
    <textarea name="$name" id="$id" rows="3" cols="60" placeholder="WKT (POINT(lon lat)) or GeoJSON">$(escape_html(text))</textarea>
    $(json_script_html(opts, id * "_mapwidget_options"))
    $(map_widget_script(id * "_div_map"))
    </div>"""
end

# --- GISModelAdmin --------------------------------------------------------------------------------------------

"""
    GISModelAdmin(; gis_widget = OSMWidget, gis_widget_kwargs = Dict()) -> NamedTuple

Django's `GISModelAdmin` (`GeoModelAdminMixin`), as `Admin.register!` options: the model's geometry fields edited
with `gis_widget(; gis_widget_kwargs...)` (an `OSMWidget`, starting at 47° N 5° E, zoom 12). A 3D field keeps the
default widget unless the widget `supports_3d`.

    Admin.register!(City; GISModelAdmin(gis_widget_kwargs = Dict(:attrs => Dict("default_lat" => 55, "default_lon" => 37)))...,
                    list_display = [:name])
"""
function GISModelAdmin(; gis_widget = OSMWidget, gis_widget_kwargs = Dict{Symbol,Any}())
    kw = Dict{Symbol,Any}(Symbol(k) => v for (k, v) in pairs(gis_widget_kwargs))
    hook = function (req, f)
        f.kind === :geometry || return nothing
        w = gis_widget(; kw...)
        geo_dim(f) < 3 || w.supports_3d || return nothing
        g = deepcopy(f)
        g.widget = w
        g
    end
    (formfield_for_dbfield = hook,)
end
