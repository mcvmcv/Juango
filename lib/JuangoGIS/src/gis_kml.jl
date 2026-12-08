# KML and KMZ: geometries as KML, views and sitemaps of a model's geometries (Django's gis shortcuts and sitemaps, #309) --
#
#     kml(Point(5, 23))                                  # "<Point><coordinates>5.0,23.0,0</coordinates></Point>"
#     render_to_kml("gis/kml/placemarks.kml", Dict("places" => places))     # an HttpResponse of KML
#     render_to_kmz(...)                                                     # the same, zipped as doc.kml
#     urlpatterns = [kml_urls()..., sitemap_urls(Dict("kml" => KMLSitemap([City, Country]), "kmz" => KMZSitemap([City])))...]
#
# `kml_urls()` serves kml/<app>/<model>/<field>.kml and .kmz: every row of the model as a placemark (its `name` and
# `description` if it has them). `KMLSitemap(sources)` lists those URLs for each geometry field of the models given
# (or `(app, model, field)` tuples; every installed model without `sources`).

kml_coords(cs) = "<coordinates>" * join(("$(c[1]),$(c[2]),$(length(c) == 3 ? c[3] : 0)" for c in cs), " ") * "</coordinates>"
"""
    kml(g::Geometry)

The geometry as KML (GEOS's `.kml`): coordinates as written, with a 0 height in 2D; the polygon rings as `LinearRing`s and
collections as a `MultiGeometry`.
"""
kml(p::Point) = "<Point>" * kml_coords(isempty(p) ? Coord[] : [coords(p)]) * "</Point>"
kml(l::LineString) = "<LineString>" * kml_coords(coords(l)) * "</LineString>"
kml_ring(r) = "<LinearRing>" * kml_coords(r) * "</LinearRing>"
kml(p::Polygon) = isempty(p.rings) ? "<Polygon></Polygon>" : (rs = coords(p);
    "<Polygon><outerBoundaryIs>" * kml_ring(rs[1]) * "</outerBoundaryIs>" *
    join("<innerBoundaryIs>" * kml_ring(r) * "</innerBoundaryIs>" for r in rs[2:end]) * "</Polygon>")
kml(g::Union{MultiPoint,MultiLineString,MultiPolygon,GeometryCollection}) = "<MultiGeometry>" * join(kml(x) for x in g.geoms) * "</MultiGeometry>"

const KML_CONTENT_TYPE = "application/vnd.google-earth.kml+xml"
const KMZ_CONTENT_TYPE = "application/vnd.google-earth.kmz"

"KML text zipped as KMZ: one deflated entry, doc.kml."
compress_kml(kml_text::AbstractString) = zip_bytes([("doc.kml", Vector{UInt8}(codeunits(kml_text)))]; deflate = true)

"`render_to_kml(template, context; request)`: the template rendered as a KML response."
render_to_kml(name, context = Dict{String,Any}(); request = nothing) =
    HttpResponse(render_to_string(name, context; request = request); content_type = KML_CONTENT_TYPE)
"`render_to_kmz(template, context; request)`: the template rendered, zipped as KMZ (doc.kml)."
render_to_kmz(name, context = Dict{String,Any}(); request = nothing) =
    HttpResponse(compress_kml(render_to_string(name, context; request = request)); content_type = KMZ_CONTENT_TYPE)

"The geometry fields of a model."
geometry_fields(@nospecialize(T::Type)) = Field[f for f in all_fields(T) if f.kind === :geometry]

"A placemark for the KML templates: the object's `name` and `description` (when it has those fields) and its KML."
function kml_place(@nospecialize(obj), kml_text)
    T = typeof(obj)
    has(n) = findfield(modelmeta(T), n) !== nothing
    Dict{String,Any}("name" => has(:name) ? getproperty(obj, :name) : string(obj),
                     "description" => has(:description) ? getproperty(obj, :description) : string(obj), "kml" => kml_text)
end

"""
    kml_view(req; label, model, field_name = nothing, compress = false)

Django's gis `kml` view: every row of the model `label.model` as a placemark of its geometry field `field_name` (the
first geometry field without one), rendered with gis/kml/placemarks.kml. A model or field that doesn't exist is a 404.
On PostgreSQL the database writes the KML (`AsKML`, in WGS84); elsewhere it's the stored geometry's.
"""
function kml_view(req::Request; label, model, field_name = nothing, compress::Bool = false, kw...)
    T = try
        get_model("$label.$model")
    catch e
        e isa ImproperlyConfigured || rethrow()
        throw(Http404("You must supply a valid app label and module name. Got \"$label.$model\""))
    end
    gfs = geometry_fields(T)
    f = field_name === nothing ? (isempty(gfs) ? nothing : gfs[1]) : findfield(modelmeta(T), Symbol(field_name))
    (f === nothing || f.kind !== :geometry) && throw(Http404("Invalid geometry field."))
    places = if backend() isa PostgresBackend
        qs = annotate(objects(T); juango_kml = AsKML(f.name))
        [kml_place(o, something(getproperty(o, :juango_kml), "")) for o in qs]
    else
        [kml_place(o, (g = getproperty(o, f.name); g === nothing ? "" : kml(g))) for o in objects(T)]
    end
    (compress ? render_to_kmz : render_to_kml)("gis/kml/placemarks.kml", Dict{String,Any}("places" => places); request = req)
end
"`kmz_view(req; label, model, field_name)`: `kml_view` zipped as KMZ."
kmz_view(req::Request; kw...) = kml_view(req; kw..., compress = true)

"""
    kml_urls(; prefix = "")

URL patterns for kml/<label>/<model>/<field_name>.kml and .kmz (named `gis_kml` and `gis_kmz`), which
`KMLSitemap` and `KMZSitemap` point at.
"""
kml_urls(; prefix = "") =
    [path(prefix * "kml/<str:label>/<str:model>/<str:field_name>.kml", name_view!((req; kw...) -> kml_view(req; kw...), "kml"); name = "gis_kml"),
     path(prefix * "kml/<str:label>/<str:model>/<str:field_name>.kmz", name_view!((req; kw...) -> kmz_view(req; kw...), "kmz"); name = "gis_kmz")]

"The `(app, model, field)` of each geometry field of `sources` (models, or such tuples; every installed model if `nothing`)."
function kml_sources(sources)
    out = NTuple{3,String}[]
    for s in something(sources, all_models())
        if s isa Type && s <: Model
            m = modelmeta(s)
            append!(out, [(m.app, lowercase(m.name), string(f.name)) for f in geometry_fields(s)])
        elseif s isa Union{Tuple,AbstractVector}
            length(s) == 3 || throw(ArgumentError("Must specify a 3-tuple of (app_label, module_name, field_name)."))
            push!(out, (string(s[1]), string(s[2]), string(s[3])))
        else
            throw(ArgumentError("KML Sources must be a model or a 3-tuple."))
        end
    end
    out
end

"""
    KMLSitemap(sources = nothing; kw...)
    KMZSitemap(sources = nothing; kw...)

A `Sitemap` of the KML (or KMZ) URL of each geometry field of `sources`: models, or `(app, model, field)` tuples
(every installed model with a geometry field without `sources`). The URLs are `kml_urls()`'s.
"""
KMLSitemap(sources = nothing; geo_format = "kml", kw...) =
    Sitemap(kml_sources(sources); location = t -> reverse_url("gis_$geo_format"; label = t[1], model = t[2], field_name = t[3]), kw...)
KMZSitemap(sources = nothing; kw...) = KMLSitemap(sources; geo_format = "kmz", kw...)
