# Django's gis_tests inspectapp (InspectDbTests) and geoadmin tests, ported (#227): inspectdb of PostGIS columns, and
# the admin's geometry widget (its map's starting place, has_changed, bad input).
# julia --project=test lib/JuangoGIS/test/django_gis_inspect_admin.jl   (see setup.jl; inspectdb's part needs PostGIS)
#
# Not translated: 3D columns, test_raster_lookup_not_allowed
# (rasters). A plain ModelAdmin has Juango's own map (its textarea shown, in the field's SRID; formfield_overrides give
# it attrs, and it starts at (0, 0), zoom 1, unless they say); GISModelAdmin (#546) gives Django's OSMWidget.
# The ogrinspect tests are in django_gis_layermap.jl.
@isdefined(TEST_SETUP_DONE) || include(joinpath(@__DIR__, "..", "..", "..", "test", "setup.jl"))
using JuangoGIS
# (PostGIS in the throwaway database, whichever file runs first: Juango creates it with the first geometry table)
IS_POSTGRES && Juango.execute("CREATE EXTENSION IF NOT EXISTS postgis")

module DgiModels
using Juango, JuangoGIS
@model struct AllFields
    name::String = CharField(max_length = 10)
    geom = PolygonField()
    point = PointField()
    route = LineStringField(srid = 2276, null = true)
    place = PointField(geography = true, null = true)
    anything = GeometryField(null = true)
    Meta(managed = Main.IS_POSTGRES, app_label = "inspectapp", table = "inspectapp_allogrfields")
end
@model struct City
    name::String = CharField(max_length = 30)
    point = PointField()
    Meta(managed = Main.IS_POSTGRES, app_label = "geoadmin", table = "dgi_city")
end
end
const DgiAllFields, DgiCity = DgiModels.AllFields, DgiModels.City

if IS_POSTGRES
    redirect_stdout(devnull) do
        Juango.sync_models!([DgiAllFields, DgiCity]); append!(PORT_MODELS, [DgiAllFields, DgiCity])
    end
    @testset "django gis_tests inspectapp: InspectDbTests" begin
        # test_geom_columns: the geometry type and SRID from geometry_columns (and geography_columns)
        out = Juango.inspectdb(; table_name_filter = ==("inspectapp_allogrfields"))
        @test occursin("using Juango, JuangoGIS", out)
        @test occursin("geom = PolygonField()", out)
        @test occursin("point = PointField()", out)
        @test occursin("route = LineStringField(srid = 2276, blank = true, null = true)", out)
        @test occursin("place = PointField(geography = true, blank = true, null = true)", out)
        @test occursin("anything = GeometryField(blank = true, null = true)", out)
        # (the management command)
        cmd = mktemp() do path, io
            redirect_stdout(() -> call_command("inspectdb", "inspectapp_allogrfields"), io); flush(io); read(path, String)
        end
        @test occursin("point = PointField()", cmd)
    end
end

@testset "django gis_tests geoadmin: GeoAdminTest" begin
    form() = Juango.ModelForm(DgiCity)
    # test_widget_empty_string / test_widget_invalid_string: the widget renders, its textarea empty
    for v in ("", "INVALID()")
        f = Juango.ModelForm(DgiCity; data = Dict("name" => "x", "point" => v))
        html = Juango.widget_html(f[:point])
        @test occursin("<textarea name=\"point\"", html) && occursin(">$(Juango.escape_html(v))</textarea>", html)
        @test !is_valid(f) && only(f.errors[:point]) == (v == "" ? "No geometry value provided." : "Invalid geometry value.")
    end
    # test_widget_has_changed (in the field's SRID, 4326; Django's test sends 3857 for its 3857 map)
    initial = Point(13.4197458572965953, 52.5194108501149799)
    changed(init, data) = :point in Juango.changed_fields(Juango.ModelForm(DgiCity; data = Dict("name" => "x", "point" => data),
                                                                           initial = Dict{Symbol,Any}(:point => init)))
    @test changed(nothing, "SRID=4326;POINT(13.5 52.6)")
    @test changed(initial, "")
    @test !changed(nothing, "")
    @test !changed(initial, "SRID=4326;POINT(13.4197458572965953 52.5194108501149799)")
    @test !changed(initial, "SRID=4326;POINT(13.41974585729659 52.51941085011497)")
    @test changed(initial, "SRID=4326;POINT(13.42 52.52)")
    # test_default_gis_widget_kwargs / test_custom_gis_widget_kwargs: where an empty map starts
    html = Juango.widget_html(form()[:point])
    @test occursin("data-default-lat=\"0\" data-default-lon=\"0\" data-default-zoom=\"1\"", html)
    Admin.register!(DgiCity; formfield_overrides = Dict(:geometry => Dict(:widget => Widget(; attrs = Dict("default_lat" => 55, "default_lon" => 37, "default_zoom" => 12)))))
    try
        ma = Admin.get_admin("geoadmin", Juango.model_name(DgiCity))
        f = Admin.configure_widgets!(ma, Juango.ModelForm(DgiCity))
        html = Juango.widget_html(f[:point])
        @test occursin("data-default-lat=\"55\" data-default-lon=\"37\" data-default-zoom=\"12\"", html)
    finally
        Admin.unregister!(DgiCity)
    end
end

@testset "django gis_tests geoadmin: GISAdminTests (#546)" begin
    Admin.register!(DgiCity; GISModelAdmin()...)
    try
        ma = Admin.get_admin("geoadmin", Juango.model_name(DgiCity))
        gform(; kw...) = Admin.configure_widgets!(ma, Juango.ModelForm(DgiCity; kw...))
        # test_default_gis_widget_kwargs
        w = gform()[:point].field.widget
        @test w isa OSMWidget && (w.attrs["default_lat"], w.attrs["default_lon"], w.attrs["default_zoom"]) == (47, 5, 12)
        # test_widget_empty_string, test_widget_invalid_string: an empty textarea (the invalid one logged)
        html = Juango.widget_html(gform(data = Dict("name" => "x", "point" => ""))[:point])
        @test occursin("<textarea id=\"id_point\" class=\"vSerializedField required\" cols=\"150\" rows=\"10\" name=\"point\" hidden></textarea>", html)
        html = @test_logs (:error, "Error creating geometry from value 'INVALID()' (String input unrecognized as WKT EWKT, and HEXEWKB.)") match_mode = :any Juango.widget_html(gform(data = Dict("name" => "x", "point" => "INVALID()"))[:point])
        @test occursin("<textarea id=\"id_point\" class=\"vSerializedField required\" cols=\"150\" rows=\"10\" name=\"point\" hidden></textarea>", html)
        # test_widget_has_changed: the map's 3857 against the field's 4326
        initial = Point(13.4197458572965953, 52.5194108501149799)
        changed(init, data) = :point in Juango.changed_fields(gform(data = Dict("name" => "x", "point" => data), initial = Dict{Symbol,Any}(:point => init)))
        @test changed(nothing, "SRID=3857;POINT(1493884.0527237 6894593.8111804)")
        @test changed(initial, "")
        @test !changed(nothing, "")
        @test !changed(initial, "SRID=3857;POINT(1493879.2754093995 6894592.019687599)")
        @test !changed(initial, "SRID=3857;POINT(1493879.2754093990 6894592.019687590)")
        @test changed(initial, "SRID=3857;POINT(1493884.0527237 6894593.8111804)")
        # (saving what the map drew: GeoJSON in 3857)
        f = gform(data = Dict("name" => "x", "point" => """{"type": "Point", "coordinates": [1493879.2754093995, 6894592.019687599]}"""))
        @test is_valid(f) && isapprox(f.cleaned_data[:point], initial; atol = 1e-6) && f.cleaned_data[:point].srid == 4326
    finally
        Admin.unregister!(DgiCity)
    end
    # test_custom_gis_widget_kwargs
    Admin.register!(DgiCity; GISModelAdmin(gis_widget_kwargs = Dict(:attrs => Dict("default_lat" => 55, "default_lon" => 37)))...)
    try
        ma = Admin.get_admin("geoadmin", Juango.model_name(DgiCity))
        w = Admin.configure_widgets!(ma, Juango.ModelForm(DgiCity))[:point].field.widget
        @test (w.attrs["default_lat"], w.attrs["default_lon"], w.attrs["default_zoom"]) == (55, 37, 12)
    finally
        Admin.unregister!(DgiCity)
    end
    # gis_widget: another widget; a 3D field keeps the default widget unless the widget supports_3d
    hook = GISModelAdmin(gis_widget = OpenLayersWidget).formfield_for_dbfield
    @test hook(nothing, PointField()).widget isa OpenLayersWidget
    @test hook(nothing, PointField(dim = 3)) === nothing
    @test hook(nothing, Juango.CharField(max_length = 3)) === nothing
    @test GISModelAdmin(gis_widget = (; kw...) -> OSMWidget(; supports_3d = true, kw...)).formfield_for_dbfield(nothing, PointField(dim = 3)).widget isa OSMWidget
end
