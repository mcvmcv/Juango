# htmx 4 and {% django_htmx_script %} (#567): after django-htmx's tests/templatetags/test_django_htmx.py (htmx_script's
# version, minified, extensions and htmax, the debug script), test_middleware.py (HtmxDetails' request_type, source,
# ptag and triggering_event) and test_http.py (PtagTests).
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "django-htmx: htmx 4, extensions, django_htmx_script, ptag (#567)" begin
    S = settings.STATIC_URL
    src(p) = "<script src=\"$S$p\" defer></script>"
    old_debug = get(settings, :DEBUG, false)
    configure!(DEBUG = false)
    try
        # versions and minified
        @test tr("{% htmx_script %}") == "<meta name=\"htmx-config\" content='$(Juango.HTMX_CONFIG)'>\n" * src("juango/htmx.min.js")
        @test endswith(tr("{% htmx_script version=2 %}"), src("juango/htmx.min.js"))
        @test endswith(tr("{% htmx_script minified=False %}"), src("juango/htmx.js"))
        @test tr("{% htmx_script version=4 %}") == src("juango/htmx-4.min.js")          # (htmx 4 swaps 422 itself: no config)
        @test tr("{% htmx_script version=4 minified=False %}") == src("juango/htmx-4.js")
        @test_throws ArgumentError tr("{% htmx_script version=3 %}")
        # extensions
        @test tr("{% htmx_script version=4 extensions=\"hx-sse\" %}") == src("juango/htmx-4.min.js") * src("juango/htmx-ext/hx-sse-4.min.js")
        @test endswith(tr("{% htmx_script extensions=\"hx-head, hx-preload\" %}"),
                       src("juango/htmx.min.js") * src("juango/htmx-ext/hx-head-2.min.js") * src("juango/htmx-ext/hx-preload-2.min.js"))
        @test tr("{% htmx_script version=4 minified=False extensions=\"hx-ptag\" %}") == src("juango/htmx-4.js") * src("juango/htmx-ext/hx-ptag-4.js")
        e = try tr("{% htmx_script extensions=\"hx-ptag\" %}"); nothing catch err; err end
        @test e isa ArgumentError && occursin("not available for htmx version 2", e.msg)
        e = try tr("{% htmx_script extensions=\"hx-nope\" %}"); nothing catch err; err end
        @test e isa ArgumentError && occursin("Unknown htmx extension \"hx-nope\"", e.msg) && occursin("htmax", e.msg)
        @test tr("{% htmx_script version=4 extensions=\"htmax\" %}") == src("juango/htmax-4.min.js")
        @test tr("{% htmx_script version=4 minified=False extensions=\"htmax\" %}") == src("juango/htmax-4.js")
        @test_throws ArgumentError tr("{% htmx_script extensions=\"htmax\" %}")
        @test_throws ArgumentError tr("{% htmx_script version=4 extensions=\"htmax, hx-sse\" %}")
        # every file it names is there
        for (k, vs) in Juango.HTMX_EXTENSIONS, v in vs, sfx in (".min", "")
            @test !isempty(Juango.findstatic("juango/htmx-ext/$k-$v$sfx.js"))
        end
        @test all(f -> !isempty(Juango.findstatic("juango/$f")), ["htmx.js", "htmx.min.js", "htmx-4.js", "htmx-4.min.js",
                                                                 "htmax-4.js", "htmax-4.min.js", "htmx-debug.js"])
        # the CSRF header: htmx 4's event
        @test occursin("htmx:config:request\",function(e){e.detail.ctx.request.headers[\"X-CSRFToken\"]=\"tok\"",
                       tr("{% htmx_script version=4 %}", Dict("csrf_token" => "tok")))
        @test occursin("htmx:configRequest\",function(e){e.detail.headers[\"X-CSRFToken\"]=\"tok\"", tr("{% htmx_script %}", Dict("csrf_token" => "tok")))
        # the debug script: only with DEBUG
        @test tr("{% django_htmx_script %}") == ""
        configure!(DEBUG = true)
        dbg = "<script src=\"$(S)juango/htmx-debug.js\" data-debug=\"True\" defer></script>"
        @test tr("{% django_htmx_script %}") == dbg
        @test tr("{% htmx_script version=4 %}") == src("juango/htmx-4.min.js") * dbg
        override_settings(SECURE_CSP = Dict("script-src" => [CSP.SELF, CSP.NONCE])) do
            @test tr("{% htmx_script version=4 %}", Dict("csp_nonce" => "n0nce")) ==
                  "<script src=\"$(S)juango/htmx-4.min.js\" defer nonce=\"n0nce\"></script>" *
                  "<script src=\"$(S)juango/htmx-debug.js\" data-debug=\"True\" defer nonce=\"n0nce\"></script>"
        end
    finally
        configure!(DEBUG = old_debug)
    end

    # HtmxDetails: htmx 4's headers
    h(hs) = HtmxDetails(Request("GET", "/"; headers = hs))
    @test h(Dict{String,String}()).request_type === nothing && h(Dict("HX-Request-Type" => "partial")).request_type == "partial"
    @test h(Dict{String,String}()).source === nothing && h(Dict("HX-Source" => "button#some-element")).source == "button#some-element"
    @test h(Dict{String,String}()).ptag === nothing && h(Dict("HX-PTag" => "abc123")).ptag == "abc123"
    @test h(Dict{String,String}()).triggering_event === nothing && h(Dict("Triggering-Event" => "{")).triggering_event === nothing
    @test h(Dict("Triggering-Event" => "%7B%22target%22%3A%20null%7D", "Triggering-Event-URI-AutoEncoded" => "true")).triggering_event ==
          Dict("target" => nothing)
    @test h(Dict("Triggering-Event" => "{\"type\": \"click\"}")).triggering_event == Dict("type" => "click")
    @test :request_type in propertynames(h(Dict{String,String}())) && tr("{{ h.source }}", Dict("h" => h(Dict("HX-Source" => "form#f")))) == "form#f"

    # hx_ptag
    abc = hx_ptag((req; kw...) -> "abc123")((req; kw...) -> HttpResponse("content"))
    nonev = hx_ptag((req; kw...) -> nothing)((req; kw...) -> HttpResponse("content"))
    custom = hx_ptag((req; kw...) -> "abc123")((req; kw...) -> (r = HttpResponse("content"); setheader!(r, "HX-PTag", "custom"); r))
    rq(m = "GET"; hs...) = Request(m, "/"; headers = Dict{String,String}(string(k) => v for (k, v) in hs))
    r = abc(rq())
    @test r.status == 200 && String(copy(r.body)) == "content" && getheader(r, "HX-PTag") == "abc123"
    r = abc(rq(; var"HX-PTag" = "abc123"))
    @test r.status == 304 && isempty(r.body) && getheader(r, "HX-PTag") == "abc123"
    r = abc(rq(; var"HX-PTag" = "old-value"))
    @test r.status == 200 && getheader(r, "HX-PTag") == "abc123"
    r = nonev(rq(; var"HX-PTag" = "abc123"))
    @test r.status == 200 && getheader(r, "HX-PTag") === nothing
    r = abc(rq("POST"; var"HX-PTag" = "abc123"))
    @test r.status == 200 && getheader(r, "HX-PTag") === nothing
    r = abc(rq("HEAD"; var"HX-PTag" = "abc123"))
    @test r.status == 304
    @test getheader(custom(rq()), "HX-PTag") == "custom"
end
