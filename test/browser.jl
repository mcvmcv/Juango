# Browser tests for live.js: headless Chromium driven over the DevTools protocol by
# test/browser/live.mjs. Opt-in (they need chromium and node): JUANGO_BROWSER_TESTS=1.
include("setup.jl")

Base.@kwdef mutable struct LiveBrowser <: LiveView
    count::Int = 0
    note::String = ""
    files::Vector{String} = String[]
end
Juango.live_snapshot(::Type{LiveBrowser}) = true
function Juango.handle_event(v::LiveBrowser, name, params)
    name == "inc" && (v.count += 1)
    name == "note" && (v.note = string(get(params, "note", "")))
    name == "drop" && error("dropping the socket on purpose")
    name == "send" && (f = params["file"]; push!(v.files, "$(f.name):$(f.size)"))
    nothing
end

@testset "live.js in a browser (#103)" begin
    write(joinpath(TPL, "live_browser.html"), """
        <!doctype html><html><body>{% liveview %}
        <p id="n">{{ count }}</p><button j-click="inc">+1</button><button j-click="drop">drop</button>
        <form j-change="note" j-debounce="50"><input id="note" name="note" value="{{ note }}"></form><p id="shown">{{ note }}</p>
        <form id="upload" j-submit="send"><input id="file" type="file" name="file"></form><p id="files">{{ files|join:"," }}</p>
        {% endliveview %}</body></html>""")
    old_urls = settings.ROOT_URLCONF
    configure!(ROOT_URLCONF = [live("browser/", LiveBrowser, "live_browser.html")], DEBUG = true)
    port = let s = Juango.Sockets.listen(Juango.Sockets.localhost, 0)
        p = Int(Juango.Sockets.getsockname(s)[2]); close(s); p
    end
    server = runserver("127.0.0.1", port; block = false, quiet = true)
    upload = joinpath(mktempdir(), "sample.txt")
    write(upload, "hello from the browser\n" ^ 3000)             # ~70 KB: more than one chunk
    try
        out = read(`node --experimental-websocket $(joinpath(@__DIR__, "browser", "live.mjs")) http://127.0.0.1:$port $upload`, String)
        r = Juango.JSON.parse(strip(split(strip(out), '\n')[end]))
        (haskey(r, "error") || get(ENV, "SHOWBROWSER", "") != "") && @info "browser test" r
        @test get(r, "loaded", false) === true && get(r, "connected", false) === true
        @test get(r, "click", false) === true
        @test get(r, "typing", false) === true && get(r, "focus", false) === true
        @test get(r, "reconnected", false) === true && get(r, "reconnect_keeps_state", false) === true && get(r, "after_reconnect", false) === true
        @test get(r, "upload", false) === true && get(r, "files_text", "") == "sample.txt:$(filesize(upload))"
    finally
        close(server)
        configure!(ROOT_URLCONF = old_urls)
        rm(joinpath(TPL, "live_browser.html"); force = true)
    end
end

@testset "admin: a many-to-many autocomplete keeps earlier choices (#488)" begin
    Admin.register!(Topic; search_fields = [:name])
    Admin.register!(Essay; autocomplete_fields = [:topics])
    try
        jl, py = create(Topic; name = "Julia"), create(Topic; name = "Python")
        create(Topic; name = "Rust")
        essay = create(Essay; title = "Languages")
        add!(essay.topics, jl)
        c = Client()
        force_login!(c, root_user())
        sel = "document.querySelector('select[name=topics]')"
        search(term) = Dict("name" => "search_" * term, "eval" => """(() => { const b = $sel.previousElementSibling;
            b.value = $(Juango.JSON.json(term)); b.dispatchEvent(new Event("input")); return true; })()""")
        chosen = "Array.from($sel.selectedOptions).map(o => o.text).sort().join(',')"
        r = run_browser_steps(c, [
            Dict("name" => "loaded", "navigate" => "/admin/project/essay/$(essay.id)/change/"),
            Dict("name" => "initial", "eval" => chosen),
            search("pyth"),
            Dict("name" => "found", "waitFor" => "Array.from($sel.options).some(o => o.text === 'Python')"),
            Dict("name" => "pick", "eval" => "(() => { Array.from($sel.options).find(o => o.text === 'Python').selected = true; return true; })()"),
            search("rus"),
            Dict("name" => "found2", "waitFor" => "Array.from($sel.options).some(o => o.text === 'Rust')"),
            Dict("name" => "kept", "eval" => chosen),
        ])
        @test get(r, "loaded", false) === true && get(r, "initial", "") == "Julia"
        @test get(r, "found", false) === true && get(r, "found2", false) === true
        @test get(r, "kept", "") == "Julia,Python"          # (the earlier choices stay chosen while searching again)
        @test isempty(get(r, "errors", ["(no results)"]))
    finally
        Admin.unregister!(Essay)
        Admin.unregister!(Topic)
    end
end

@testset "admin: an inline's Add another and Remove, with formset:added / formset:removed (#526)" begin
    Admin.register!(Essay; inlines = [Admin.TabularInline(Step146; extra = 0, max_num = 2, fields = [:text])])
    try
        c = Client()
        force_login!(c, root_user())
        names = "Array.from(document.querySelectorAll('#step146_set-group tr.dynamic-step146_set input[name\$=\"-text\"]')).map(i => i.name).join(',')"
        total = "document.getElementById('id_step146_set-TOTAL_FORMS').value"
        add = "document.querySelector('#step146_set-group .add-row a')"
        r = run_browser_steps(c, [
            Dict("name" => "loaded", "navigate" => "/admin/project/essay/add/"),
            Dict("name" => "listen", "eval" => """(() => { window.added = []; window.removed = [];
                document.addEventListener('formset:added', e => added.push(e.detail.formsetName + ':' + e.target.id));
                document.addEventListener('formset:removed', e => removed.push(e.detail.formsetName)); return true; })()"""),
            Dict("name" => "addtext", "eval" => "$add.textContent"),
            Dict("name" => "add2", "eval" => "(() => { $add.click(); $add.click(); return [$names, $total, window.added.join(',')]; })()"),
            # (max_num 2: the add link hides)
            Dict("name" => "maxed", "eval" => "$add.closest('.add-row').style.display"),
            Dict("name" => "remove", "eval" => """(() => { document.querySelector('#step146_set-0 .inline-deletelink').click();
                return [$names, $total, window.removed.join(','), $add.closest('.add-row').style.display]; })()"""),
            Dict("name" => "fill", "eval" => """(() => { document.querySelector('input[name=title]').value = 'Browser essay';
                document.querySelector('input[name="step146_set-0-text"]').value = 'one step';
                document.querySelector('form input[name=_save]') ? document.querySelector('form input[name=_save]').click() : document.querySelector('#content form').submit();
                return true; })()"""),
            Dict("name" => "saved", "waitFor" => "location.pathname.endsWith('/essay/')"),
        ])
        @test get(r, "loaded", false) === true && get(r, "addtext", "") == "Add another Step146"
        @test get(r, "add2", nothing) == ["step146_set-0-text,step146_set-1-text", "2", "step146_set:step146_set-0,step146_set:step146_set-1"]
        @test get(r, "maxed", "") == "none"
        @test get(r, "remove", nothing) == ["step146_set-0-text", "1", "step146_set", ""]
        @test get(r, "saved", false) === true
        e = get(Essay; title = "Browser essay")
        @test [s.text for s in filter(Step146; essay = e)] == ["one step"]
        @test isempty(get(r, "errors", ["(no results)"]))
    finally
        Admin.unregister!(Essay)
    end
end

@testset "JuangoGIS: the map widget draws lines and polygons (#546)" begin
    @eval using JuangoGIS
    form() = Juango.Form([:area => JuangoGIS.PolygonField(widget = JuangoGIS.OSMWidget()),
                          :spots => JuangoGIS.MultiPointField(),
                          :any => JuangoGIS.GeometryField(widget = JuangoGIS.BaseGeometryWidget())])
    page(req) = HttpResponse("<!doctype html><html><body><form method='post'>" * Juango.as_p(form()) * "</form></body></html>")
    old_urls = settings.ROOT_URLCONF
    configure!(ROOT_URLCONF = [path("gismap/", page)])
    try
        w(id) = "JuangoMapWidget.widgets.$id"
        click(id, lat, lng) = "$(w(id)).map.fire('click', {latlng: L.latLng($lat, $lng)})"
        r = run_browser_steps(Client(), [
            Dict("name" => "loaded", "navigate" => "/gismap/"),
            Dict("name" => "leaflet", "waitFor" => "!!(window.L && window.JuangoMapWidget && $(w("id_area")))", "ms" => 15000),
            # a polygon: three clicks and a double click; the textarea holds GeoJSON in Web Mercator (OSMWidget's)
            Dict("name" => "polygon", "eval" => """(() => { $(click("id_area", 0, 0)); $(click("id_area", 0, 10)); $(click("id_area", 10, 10));
                $(w("id_area")).map.fire('dblclick'); return document.getElementById('id_area').value; })()"""),
            # one polygon only: more clicks draw nothing
            Dict("name" => "single", "eval" => "(() => { $(click("id_area", 20, 20)); return $(w("id_area")).features.length; })()"),
            # a midpoint dragged adds a vertex
            Dict("name" => "midpoint", "eval" => """(() => { const m = $(w("id_area")).handles.getLayers().find(l => l.options.icon.options.className === 'geo-midpoint');
                m.setLatLng(L.latLng(-5, 5)); m.fire('dragend'); return JSON.parse(document.getElementById('id_area').value).coordinates[0].length; })()"""),
            # "Delete all Features" empties it
            Dict("name" => "cleared", "eval" => """(() => { document.querySelector('#id_area_div_map .clear_features a').click();
                return [document.getElementById('id_area').value, $(w("id_area")).features.length]; })()"""),
            # a MultiPoint field takes several points, as EWKT (the field's own map)
            Dict("name" => "multipoint", "eval" => """(() => { $(click("id_spots", 1, 2)); $(click("id_spots", 3, 4));
                return document.getElementById('id_spots').value; })()"""),
            # a GeometryField: Point, Line and Polygon buttons; a line ends on its last vertex (WKT in 4326: BaseGeometryWidget)
            Dict("name" => "buttons", "eval" => "Array.from(document.querySelectorAll('#id_any_div_map .geo-button')).map(b => b.textContent).join(',')"),
            Dict("name" => "line", "eval" => """(() => { const x = $(w("id_any")); x.setDrawType('LineString'); $(click("id_any", 1, 1)); $(click("id_any", 2, 3));
                x.finish(); return document.getElementById('id_any').value; })()"""),
        ])
        haskey(r, "error") && println(stderr, "map widget browser test: ", r["error"])
        if get(r, "leaflet", false) !== true
            @info "map widget browser test skipped: Leaflet didn't load from unpkg" r
            @test_skip false
        else
            poly = Juango.JSON.parse(r["polygon"])
            @test poly["type"] == "Polygon" && length(poly["coordinates"][1]) == 4
            @test isapprox(poly["coordinates"][1][3][1], 1113194.9; atol = 1) && isapprox(poly["coordinates"][1][3][2], 1118889.97; atol = 1)
            @test r["single"] == 1 && r["midpoint"] == 5
            @test r["cleared"] == ["", 0]
            @test r["multipoint"] == "SRID=4326;MULTIPOINT((2 1), (4 3))"
            @test r["buttons"] == "Point,Line,Polygon,Finish"
            @test r["line"] == "LINESTRING(1 1, 3 2)"
            @test isempty(get(r, "errors", ["(no results)"]))
        end
    finally
        configure!(ROOT_URLCONF = old_urls)
    end
end
