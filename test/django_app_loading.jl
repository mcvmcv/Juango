# Juango's counterparts of Django's app_loading, no_models, async/asgi and autoreload tests (#313). Django's
# test Python's import machinery (eggs, a module failing to import, ASGI and WSGI handlers, the file watcher);
# Juango's apps are App values, its server HTTP.jl's, and its reloading Revise.jl's. So these test the same
# ideas there: an app with no models (templates and a ready hook only), overlapping requests to the live
# server, and runserver's --noreload. (The registry's other cases, bad labels, unknown or duplicate apps and
# `requires`, are in migrations.jl's "apps" testset.)
# julia --project=test test/django_app_loading.jl   (see setup.jl)
@isdefined(TEST_SETUP_DONE) || include("setup.jl")

@testset "app_loading, no_models: an app without models" begin
    quiet(f) = redirect_stdout(f, devnull)
    dir = mktempdir()
    mkpath(joinpath(dir, "templates", "plainapp"))
    write(joinpath(dir, "templates", "plainapp", "hi.html"), "plain {{ x }}")
    calls = Ref(0)
    plain = App("plainapp"; path = dir, ready = () -> (calls[] += 1))
    old = settings.INSTALLED_APPS
    try
        configure!(INSTALLED_APPS = vcat(collect(Any, old), [plain]))
        @test calls[] == 1 && is_installed("plainapp") && get_app("plainapp") === plain
        @test isempty(app_models("plainapp")) && isempty(app_models(plain))
        @test render_to_string("plainapp/hi.html", Dict{String,Any}("x" => 1)) == "plain 1"       # its templates
        @test_throws Juango.ImproperlyConfigured get_model("plainapp.Thing")
        # migrations, checks and the admin pass it by
        @test isempty(quiet(() -> makemigrations(app = "plainapp", questioner = _ -> false)))
        @test !("plainapp" in Juango.Migrations.migrated_apps())
        quiet(() -> migrate())
        @test !any(m -> occursin("plainapp", string(m)), run_checks())
        c = Client(); force_login!(c, root_user())
        r = get(c, "/admin/")
        @test r.status == 200 && !occursin("Plainapp", text(r))
        @test get(c, "/admin/plainapp/").status == 404
    finally
        configure!(INSTALLED_APPS = old)
    end
    @test !is_installed("plainapp")
end

dal_get(url) = Juango.HTTP.get(url; status_exception = false, retry = false)

@testset "async, asgi: overlapping requests to the live server" begin
    started = Channel{Nothing}(1)
    slow(req) = (put!(started, nothing); sleep(3); HttpResponse("slow"))
    fast(req) = HttpResponse("fast")
    override_settings(ROOT_URLCONF = [path("slow/", slow), path("fast/", fast)], DEBUG = false) do
        with_live_server(static = false) do s
            t = @async dal_get(s.url * "/slow/")
            take!(started)                                   # the slow view is running
            t0 = time()
            r = dal_get(s.url * "/fast/")
            @test r.status == 200 && String(r.body) == "fast" && time() - t0 < 2.5   # not held up by it
            @test !istaskdone(t)
            @test String(fetch(t).body) == "slow"
            # many at once, each answered
            rs = asyncmap(_ -> String(dal_get(s.url * "/fast/").body), 1:20)
            @test all(==("fast"), rs)
        end
    end
end

@testset "autoreload: runserver --noreload" begin
    old = Juango.RELOAD[]
    try
        s = Juango.runserver("127.0.0.1", 0; block = false, quiet = true, reload = false)
        @test Juango.RELOAD[] == false
        close(s)
        # reloading asked for, but no Revise.jl loaded: off, and the banner doesn't claim it
        out = mktemp() do p, io
            s2 = redirect_stdout(() -> Juango.runserver("127.0.0.1", 0; block = false, reload = true), io)
            close(s2); flush(io); read(p, String)
        end
        Juango.revise_module() === nothing && @test Juango.RELOAD[] == false && !occursin("Reloading changed code", out)
        # a new project's manage.jl loads Revise for runserver unless --noreload, and says how to install it
        root = redirect_stdout(() -> startproject("dal_proj"; dir = mktempdir(), develop = false), devnull)
        src = read(joinpath(root, "manage.jl"), String)
        @test occursin("!(\"--noreload\" in ARGS)", src) && occursin("Install Revise.jl", src)
    finally
        Juango.RELOAD[] = old
    end
end
